#include <cups/cups.h>
#include <string.h>

// Ask the device, not the local scheduler. No jobs are created.
static inline int tp_device_state(cups_dest_t *dest) {
    char resource[1024] = {0};
    http_t *http = cupsConnectDest(dest, CUPS_DEST_FLAGS_DEVICE, 3500, NULL,
                                   resource, sizeof resource, NULL, NULL);
    if (!http) return -1;
    httpSetTimeout(http, 4.0, NULL, NULL);
    char host[1024] = {0}, uri[4096] = {0};
    httpGetHostname(http, host, sizeof host);
    httpAssembleURI(HTTP_URI_CODING_ALL, uri, sizeof uri, httpIsEncrypted(http) ? "ipps":"ipp",
                    NULL, host, httpAddrPort(httpGetAddress(http)), resource);
    ipp_t *req = ippNewRequest(IPP_OP_GET_PRINTER_ATTRIBUTES);
    ippAddString(req, IPP_TAG_OPERATION, IPP_TAG_URI, "printer-uri", NULL, uri);
    const char *attrs[] = {"printer-state", "printer-is-accepting-jobs"};
    ippAddStrings(req, IPP_TAG_OPERATION, IPP_TAG_KEYWORD, "requested-attributes", 2, NULL, attrs);
    ipp_t *response = cupsDoRequest(http, req, resource);
    int state = 0;
    if (response && ippGetStatusCode(response) < IPP_STATUS_ERROR_BAD_REQUEST) {
        ipp_attribute_t *a = ippFindAttribute(response, "printer-state", IPP_TAG_ENUM);
        ipp_attribute_t *accept = ippFindAttribute(response, "printer-is-accepting-jobs", IPP_TAG_BOOLEAN);
        if (a) state = ippGetInteger(a,0);
        if (accept && !ippGetBoolean(accept,0)) state = 6;
    }
    if (response) ippDelete(response);
    httpClose(http);
    return state;
}
