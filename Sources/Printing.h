#include <cups/cups.h>
#include <string.h>

#include <cups/pwg.h>

// The caller owns the returned IPP response. Only send Get-Printer-Attributes.
static inline ipp_t *tp_attributes(cups_dest_t *dest, int device) {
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
    ipp_t *req = ippNewRequest(IPP_OP_GET_PRINTER_ATTRIBUTES);
    if (!req) { if (http) httpClose(http); return NULL; }
    ippAddString(req, IPP_TAG_OPERATION, IPP_TAG_URI, "printer-uri", NULL, uri);
    const char *attrs[] = {
        "printer-state", "printer-is-accepting-jobs", "media-supported", "media-default",
        "media-col-database", "media-type-supported", "media-source-supported",
        "print-color-mode-supported", "print-quality-supported", "printer-resolution-supported",
        "sides-supported", "copies-supported", "print-content-optimize-supported",
        "print-rendering-intent-supported", "print-scaling-supported"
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

// Query the local scheduler only for jobs that need an explanation.
static inline void tp_job_detail(int id, char *buffer, size_t size) {
    char uri[128];
    snprintf(uri, sizeof uri, "ipp://localhost/jobs/%d", id);
    ipp_t *req = ippNewRequest(IPP_OP_GET_JOB_ATTRIBUTES);
    if (!req) return;
    ippAddString(req, IPP_TAG_OPERATION, IPP_TAG_URI, "job-uri", NULL, uri);
    ippAddString(req, IPP_TAG_OPERATION, IPP_TAG_NAME, "requesting-user-name", NULL, cupsUser());
    const char *attrs[] = {"job-state-message", "job-state-reasons"};
    ippAddStrings(req, IPP_TAG_OPERATION, IPP_TAG_KEYWORD, "requested-attributes", 2, NULL, attrs);
    ipp_t *response = cupsDoRequest(NULL, req, "/jobs/");
    if (!response) return;
    if (ippGetStatusCode(response) < IPP_STATUS_ERROR_BAD_REQUEST) {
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
