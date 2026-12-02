package wasmkit

import (
	"errors"
	"runtime"
	"strconv"
	"unsafe"
)

const (
	MethodGET    int32 = 0
	MethodPOST   int32 = 1
	MethodPUT    int32 = 2
	MethodDELETE int32 = 3
)

//go:wasmimport esp_http request
func hostHTTPRequest(method int32, urlPtr unsafe.Pointer, urlLen int32, bodyPtr unsafe.Pointer, bodyLen int32, timeoutMs int32) int32

//go:wasmimport esp_http status_code
func hostHTTPStatusCode(handle int32) int32

//go:wasmimport esp_http body_len
func hostHTTPBodyLen(handle int32) int32

//go:wasmimport esp_http body_read
func hostHTTPBodyRead(handle int32, offset int32, dstPtr unsafe.Pointer, cap int32) int32

//go:wasmimport esp_http close
func hostHTTPClose(handle int32) int32

// HTTPRequest executes an HTTP/HTTPS call through the host runtime (`esp_http`).
func HTTPRequest(method int32, url string, body []byte, timeoutMs int32) (int, []byte, error) {
	if url == "" {
		return 0, nil, errors.New("empty url")
	}
	var bodyPtr unsafe.Pointer
	if len(body) > 0 {
		bodyPtr = unsafe.Pointer(&body[0])
	}
	uPtr := unsafe.Pointer(unsafe.StringData(url))
	h := hostHTTPRequest(method, uPtr, int32(len(url)), bodyPtr, int32(len(body)), timeoutMs)
	runtime.KeepAlive(url)
	runtime.KeepAlive(body)
	if h <= 0 {
		return 0, nil, errors.New("http err " + strconv.Itoa(int(h)))
	}
	defer hostHTTPClose(h)

	status := int(hostHTTPStatusCode(h))
	total := int(hostHTTPBodyLen(h))
	if total <= 0 {
		return status, nil, nil
	}

	out := make([]byte, total)
	off := 0
	for off < total {
		n := int(hostHTTPBodyRead(h, int32(off), unsafe.Pointer(&out[off]), int32(total-off)))
		if n <= 0 {
			break
		}
		off += n
	}
	return status, out[:off], nil
}

// HTTPGet performs an HTTP/HTTPS GET request via the host runtime.
func HTTPGet(url string, timeoutMs int32) (int, []byte, error) {
	return HTTPRequest(MethodGET, url, nil, timeoutMs)
}
