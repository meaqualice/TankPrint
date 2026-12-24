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

// Send hold/release/cancel to the same configured scheduler used for Get-Jobs.
static inline int tp_control_job(const char *queue, int id, ipp_op_t op) {
    if (!queue || id <= 0 || (op != IPP_OP_HOLD_JOB && op != IPP_OP_RELEASE_JOB &&
                             op != IPP_OP_CANCEL_JOB)) return 0;
    char resource[1024], uri[2048];
    int n = snprintf(resource, sizeof resource, "/printers/%s", queue);
    if (n <= 0 || (size_t)n >= sizeof resource ||
        httpAssembleURI(HTTP_URI_CODING_ALL, uri, sizeof uri, "ipp", NULL, "localhost", ippPort(),
                        resource) != HTTP_URI_STATUS_OK) return 0;
    ipp_t *req = ippNewRequest(op);
    if (!req) return 0;
    ippAddString(req, IPP_TAG_OPERATION, IPP_TAG_URI, "printer-uri", NULL, uri);
    ippAddInteger(req, IPP_TAG_OPERATION, IPP_TAG_INTEGER, "job-id", id);
    ippAddString(req, IPP_TAG_OPERATION, IPP_TAG_NAME, "requesting-user-name", NULL, cupsUser());
    ipp_t *response = cupsDoRequest(NULL, req, resource);
    if (!response) return 0;
    int ok = ippGetStatusCode(response) < IPP_STATUS_ERROR_BAD_REQUEST;
    ippDelete(response);
    return ok;
}

// Optional scheduler count. Never infer physical output from job state or impressions.
static inline void tp_job_detail(int id, const char *expected_name, char *buffer, size_t size, int *sheets) {
    *sheets = -1;
    char uri[128];
    snprintf(uri, sizeof uri, "ipp://localhost/jobs/%d", id);
    ipp_t *req = ippNewRequest(IPP_OP_GET_JOB_ATTRIBUTES);
    if (!req) return;
    ippAddString(req, IPP_TAG_OPERATION, IPP_TAG_URI, "job-uri", NULL, uri);
    ippAddString(req, IPP_TAG_OPERATION, IPP_TAG_NAME, "requesting-user-name", NULL, cupsUser());
    const char *attrs[] = {"job-state-message", "job-state-reasons", "job-media-sheets-completed", "job-name"};
    ippAddStrings(req, IPP_TAG_OPERATION, IPP_TAG_KEYWORD, "requested-attributes", 4, NULL, attrs);
    ipp_t *response = cupsDoRequest(NULL, req, "/jobs/");
    if (!response) return;
    ipp_attribute_t *name = ippFindAttribute(response, "job-name", IPP_TAG_ZERO);
    const char *actual_name = name ? ippGetString(name, 0, NULL) : NULL;
    if (ippGetStatusCode(response) < IPP_STATUS_ERROR_BAD_REQUEST &&
        actual_name && expected_name && !strcmp(actual_name, expected_name)) {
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
