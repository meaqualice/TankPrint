#include <cups/cups.h>
#include <string.h>

#include <cups/pwg.h>

// The caller owns the response. Probe 0 reads capabilities. Probes 1-3
// validate attributes only, never create a job or transfer document data.
static inline ipp_t *tp_query(cups_dest_t *dest, int device, int probe) {
    char resource[1024] = {0}, host[1024] = "localhost", uri[4096] = {0};
    http_t *http = NULL;
    if (device) {
        http = cupsConnectDest(dest, CUPS_DEST_FLAGS_DEVICE, 3500, NULL,
                               resource, sizeof resource, NULL, NULL);
        if (!http) return NULL;
        httpSetTimeout(http, 4.0, NULL, NULL);
        httpGetHostname(http, host, sizeof host);
    } else {
        snprintf(resource, sizeof resource, "/printers/%s", dest->name);
    }
    httpAssembleURI(HTTP_URI_CODING_ALL, uri, sizeof uri,
                    http && httpIsEncrypted(http) ? "ipps" : "ipp", NULL, host,
                    http ? httpAddrPort(httpGetAddress(http)) : ippPort(), resource);
    ipp_t *req = ippNewRequest(probe ? IPP_OP_VALIDATE_JOB : IPP_OP_GET_PRINTER_ATTRIBUTES);
    if (!req) { if (http) httpClose(http); return NULL; }
    ippAddString(req, IPP_TAG_OPERATION, IPP_TAG_URI, "printer-uri", NULL, uri);
    if (probe) {
        ippAddString(req, IPP_TAG_OPERATION, IPP_TAG_NAME, "requesting-user-name", NULL, cupsUser());
        ippAddBoolean(req, IPP_TAG_OPERATION, "ipp-attribute-fidelity", 1);
        if (probe & 1)
            ippAddString(req, IPP_TAG_JOB, IPP_TAG_KEYWORD, "print-color-mode", NULL, "monochrome");
        if (probe & 2)
            ippAddResolution(req, IPP_TAG_JOB, "printer-resolution", IPP_RES_PER_INCH, 1200, 1200);
        ipp_t *result = cupsDoRequest(http, req, resource);
        if (http) httpClose(http);
        return result;
    }
    const char *attrs[] = {
        "printer-state", "printer-is-accepting-jobs", "media-supported", "media-default",
        "media-col-database", "media-type-supported", "media-source-supported",
        "print-color-mode-supported", "print-quality-supported", "printer-resolution-supported",
        "sides-supported", "copies-supported", "print-content-optimize-supported",
        "print-rendering-intent-supported", "print-scaling-supported",
        "job-creation-attributes-supported", "skip-blank-pages-supported"
    };
    ippAddStrings(req, IPP_TAG_OPERATION, IPP_TAG_KEYWORD, "requested-attributes",
                  sizeof(attrs) / sizeof(attrs[0]), NULL, attrs);
    ipp_t *response = cupsDoRequest(http, req, resource);
    if (http) httpClose(http);
    if (response && ippGetStatusCode(response) >= IPP_STATUS_ERROR_BAD_REQUEST) {
        ippDelete(response);
        return NULL;
    }
    return response;
}

static inline ipp_t *tp_attributes(cups_dest_t *dest, int device) {
    return tp_query(dest, device, 0);
}

// Optional scheduler count. Never infer physical output from job state or impressions.
static inline void tp_job_detail(int id, char *buffer, size_t size, int *sheets) {
    *sheets = -1;
    char uri[128];
    snprintf(uri, sizeof uri, "ipp://localhost/jobs/%d", id);
    ipp_t *req = ippNewRequest(IPP_OP_GET_JOB_ATTRIBUTES);
    if (!req) return;
    ippAddString(req, IPP_TAG_OPERATION, IPP_TAG_URI, "job-uri", NULL, uri);
    ippAddString(req, IPP_TAG_OPERATION, IPP_TAG_NAME, "requesting-user-name", NULL, cupsUser());
    const char *attrs[] = {"job-state-message", "job-state-reasons", "job-media-sheets-completed"};
    ippAddStrings(req, IPP_TAG_OPERATION, IPP_TAG_KEYWORD, "requested-attributes", 3, NULL, attrs);
    ipp_t *response = cupsDoRequest(NULL, req, "/jobs/");
    if (!response) return;
    if (ippGetStatusCode(response) < IPP_STATUS_ERROR_BAD_REQUEST) {
        ipp_attribute_t *count = ippFindAttribute(response, attrs[2], IPP_TAG_INTEGER);
        if (count) *sheets = ippGetInteger(count, 0);
        for (int i = 0; i < 2; i++) {
            ipp_attribute_t *attr = ippFindAttribute(response, attrs[i], IPP_TAG_ZERO);
            const char *text = attr ? ippGetString(attr, 0, NULL) : NULL;
            if (text && *text && strcmp(text, "none")) {
                snprintf(buffer, size, "%s", text);
                break;
            }
        }
    }
    ippDelete(response);
}
