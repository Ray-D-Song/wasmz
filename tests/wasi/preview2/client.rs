use wasip2::http::{outgoing_handler, types::*};

fn main() {
    let mut args = std::env::args().skip(1);
    let mode = args.next().unwrap();
    let authority = args.next().unwrap();
    let fields = Fields::from_list(&[("x-test".into(), b"value".to_vec())]).unwrap();
    assert!(fields.has("X-Test"));
    assert_eq!(fields.get("x-test"), vec![b"value".to_vec()]);
    let copy = fields.clone();
    copy.set("x-test", &[b"one".to_vec(), b"two".to_vec()])
        .unwrap();
    assert_eq!(copy.entries().len(), 2);
    copy.delete("x-test").unwrap();
    assert!(!copy.has("x-test"));
    assert!(copy.append("bad header", b"x").is_err());
    assert!(copy.append("x-test", b"bad\r\nvalue").is_err());
    let request = OutgoingRequest::new(fields);
    request.set_method(&Method::Post).unwrap();
    request
        .set_scheme(Some(if mode.starts_with("tls") {
            &Scheme::Https
        } else {
            &Scheme::Http
        }))
        .unwrap();
    request.set_authority(Some(&authority)).unwrap();
    request.set_path_with_query(Some("/sample")).unwrap();
    assert!(matches!(request.method(), Method::Post));
    assert!(request.scheme().is_some());
    assert_eq!(request.authority().unwrap(), authority);
    assert_eq!(request.path_with_query().unwrap(), "/sample");
    assert_eq!(request.headers().get("x-test")[0], b"value");
    let options = RequestOptions::new();
    options.set_connect_timeout(Some(5_000_000_000)).unwrap();
    options
        .set_between_bytes_timeout(Some(5_000_000_000))
        .unwrap();
    assert_eq!(options.connect_timeout(), Some(5_000_000_000));
    assert_eq!(options.between_bytes_timeout(), Some(5_000_000_000));
    assert_eq!(options.first_byte_timeout(), None);
    if mode == "timeout" {
        options.set_first_byte_timeout(Some(50_000_000)).unwrap();
    }
    let body = request.body().unwrap();
    let future = outgoing_handler::handle(request, Some(options));
    if mode == "denied" {
        assert!(matches!(future, Err(ErrorCode::HttpRequestDenied)));
        return;
    }
    let future = future.unwrap();
    {
        let w = body.write().unwrap();
        w.blocking_write_and_flush(b"hello").unwrap();
    }
    OutgoingBody::finish(body, None).unwrap();
    if mode == "cancel" {
        return;
    }
    future.subscribe().block();
    let result = future.get().unwrap().unwrap();
    if mode == "timeout" {
        assert!(matches!(result, Err(ErrorCode::ConnectionReadTimeout)));
        return;
    }
    if mode == "tls-denied" {
        assert!(result.is_err());
        return;
    }
    let response = result.unwrap();
    assert_eq!(response.status(), 201);
    assert_eq!(response.headers().get("x-path")[0], b"/sample");
    let incoming = response.consume().unwrap();
    {
        let stream = incoming.stream().unwrap();
        let mut out = Vec::new();
        while let Ok(b) = stream.blocking_read(4096) {
            out.extend(b);
        }
        println!("{}", String::from_utf8(out).unwrap());
    }
    let trailers = IncomingBody::finish(incoming);
    trailers.subscribe().block();
    trailers.get().unwrap().unwrap().unwrap();
}
