use wasip2::http::types::*;
struct Proxy;
impl wasip2::exports::http::incoming_handler::Guest for Proxy {
    fn handle(request: IncomingRequest, out: ResponseOutparam) {
        let path = request.path_with_query().unwrap();
        assert!(matches!(request.method(), Method::Post | Method::Get));
        assert!(request.scheme().is_some());
        assert!(request.authority().is_some());
        assert!(request.headers().append("x-test", b"blocked").is_err());
        let headers = Fields::new();
        headers.append("x-path", path.as_bytes()).unwrap();
        let response = OutgoingResponse::new(headers);
        response.set_status_code(201).unwrap();
        assert_eq!(response.status_code(), 201);
        assert_eq!(response.headers().get("x-path")[0], path.as_bytes());
        let body = response.body().unwrap();
        ResponseOutparam::set(out, Ok(response));
        let input = request.consume().unwrap();
        {
            let reader = input.stream().unwrap();
            let writer = body.write().unwrap();
            writer.blocking_write_and_flush(b"echo:").unwrap();
            while let Ok(bytes) = reader.blocking_read(4096) {
                writer.blocking_write_and_flush(&bytes).unwrap();
            }
        }
        let trailers = IncomingBody::finish(input);
        trailers.subscribe().block();
        let reply = trailers.get().unwrap().unwrap().unwrap().map(|fields| {
            let result = Fields::new();
            for value in fields.get("x-check") {
                result.append("x-echo", &value).unwrap();
            }
            result
        });
        OutgoingBody::finish(body, reply).unwrap();
    }
}
wasip2::http::proxy::export!(Proxy);
