use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream, ToSocketAddrs, UdpSocket};

fn main() -> std::io::Result<()> {
    let mode = std::env::args().nth(1).unwrap();
    if mode == "denied" {
        assert!(TcpListener::bind("127.0.0.1:0").is_err());
        assert!(TcpStream::connect("127.0.0.1:80").is_err());
        assert!(("localhost", 80).to_socket_addrs().is_err());
        return Ok(());
    }
    let ip = if mode == "v6" { "::1" } else { "127.0.0.1" };
    assert!(("localhost", 80)
        .to_socket_addrs()?
        .any(|a| a.ip().is_loopback()));
    use wasip2::sockets::{network::IpAddressFamily, tcp_create_socket, udp_create_socket};
    let family = if mode == "v6" {
        IpAddressFamily::Ipv6
    } else {
        IpAddressFamily::Ipv4
    };
    let tcp = tcp_create_socket::create_tcp_socket(family).unwrap();
    assert_eq!(tcp.address_family(), family);
    assert!(!tcp.is_listening());
    assert!(tcp.finish_bind().is_err());
    assert!(tcp.finish_connect().is_err());
    assert!(tcp.finish_listen().is_err());
    tcp.set_listen_backlog_size(4).unwrap();
    tcp.set_keep_alive_enabled(true).unwrap();
    assert!(tcp.keep_alive_enabled().unwrap());
    tcp.set_keep_alive_count(3).unwrap();
    assert_eq!(tcp.keep_alive_count().unwrap(), 3);
    tcp.set_keep_alive_idle_time(2_000_000_000).unwrap();
    assert_eq!(tcp.keep_alive_idle_time().unwrap(), 2_000_000_000);
    tcp.set_keep_alive_interval(1_000_000_000).unwrap();
    assert_eq!(tcp.keep_alive_interval().unwrap(), 1_000_000_000);
    tcp.set_hop_limit(42).unwrap();
    assert_eq!(tcp.hop_limit().unwrap(), 42);
    tcp.set_send_buffer_size(8192).unwrap();
    tcp.set_receive_buffer_size(8192).unwrap();
    assert!(tcp.send_buffer_size().unwrap() >= 8192);
    assert!(tcp.receive_buffer_size().unwrap() >= 8192);
    let udp = udp_create_socket::create_udp_socket(family).unwrap();
    assert_eq!(udp.address_family(), family);
    udp.set_unicast_hop_limit(43).unwrap();
    assert_eq!(udp.unicast_hop_limit().unwrap(), 43);
    udp.set_send_buffer_size(8192).unwrap();
    udp.set_receive_buffer_size(8192).unwrap();
    assert!(udp.send_buffer_size().unwrap() >= 8192);
    assert!(udp.receive_buffer_size().unwrap() >= 8192);
    use wasip2::sockets::{
        instance_network::instance_network,
        ip_name_lookup::resolve_addresses,
        network::{IpSocketAddress, Ipv4SocketAddress, Ipv6SocketAddress},
    };
    let net = instance_network();
    let names = resolve_addresses(&net, "localhost").unwrap();
    names.subscribe().block();
    assert!(names.resolve_next_address().unwrap().is_some());
    let bind = if mode == "v6" {
        IpSocketAddress::Ipv6(Ipv6SocketAddress {
            port: 0,
            flow_info: 0,
            address: (0, 0, 0, 0, 0, 0, 0, 1),
            scope_id: 0,
        })
    } else {
        IpSocketAddress::Ipv4(Ipv4SocketAddress {
            port: 0,
            address: (127, 0, 0, 1),
        })
    };
    tcp.start_bind(&net, bind).unwrap();
    tcp.subscribe().block();
    tcp.finish_bind().unwrap();
    tcp.start_listen().unwrap();
    tcp.subscribe().block();
    tcp.finish_listen().unwrap();
    assert!(tcp.is_listening());
    assert!(!tcp.subscribe().ready());
    udp.start_bind(&net, bind).unwrap();
    udp.subscribe().block();
    udp.finish_bind().unwrap();
    {
        let (incoming, outgoing) = udp.stream(None).unwrap();
        assert!(!incoming.subscribe().ready());
        outgoing.subscribe().block();
        assert!(outgoing.check_send().unwrap() > 0);
        assert!(incoming.receive(1).unwrap().is_empty());
    }
    let listener = TcpListener::bind((ip, 0))?;
    let mut client = TcpStream::connect(listener.local_addr()?)?;
    let (mut server, _) = listener.accept()?;
    if mode != "v6" {
        client.set_ttl(42)?;
        assert_eq!(client.ttl()?, 42);
    }
    assert_eq!(client.peer_addr()?, listener.local_addr()?);
    let mut buf = [0; 4];
    client.write_all(b"ping")?;
    server.read_exact(&mut buf)?;
    assert_eq!(&buf, b"ping");
    server.write_all(b"pong")?;
    client.read_exact(&mut buf)?;
    assert_eq!(&buf, b"pong");
    client.shutdown(std::net::Shutdown::Write)?;
    assert_eq!(server.read(&mut buf)?, 0);
    let a = UdpSocket::bind((ip, 0))?;
    let b = UdpSocket::bind((ip, 0))?;
    a.send_to(b"test", b.local_addr()?)?;
    assert_eq!(b.recv_from(&mut buf)?, (4, a.local_addr()?));
    assert_eq!(&buf, b"test");
    b.connect(a.local_addr()?)?;
    assert_eq!(b.peer_addr()?, a.local_addr()?);
    b.send(b"back")?;
    assert_eq!(a.recv(&mut buf)?, 4);
    assert_eq!(&buf, b"back");
    println!("ok");
    Ok(())
}
