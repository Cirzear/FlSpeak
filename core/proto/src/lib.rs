//! tsclient-rs 的窄封装：连接选项装配、显式端口与 Android SRV 适配及传输主机校验。

use std::net::{IpAddr, Ipv4Addr};
use std::sync::{Arc, OnceLock};
use std::time::Duration;

use hickory_resolver::TokioResolver;
use hickory_resolver::config::ResolverOpts;
#[cfg(any(target_os = "android", test))]
use hickory_resolver::config::{ConnectionConfig, NameServerConfig, ResolveHosts, ResolverConfig};
use hickory_resolver::lookup::Lookup;
#[cfg(any(target_os = "android", test))]
use hickory_resolver::net::runtime::TokioRuntimeProvider;
use hickory_resolver::proto::rr::RData;
#[cfg(target_os = "android")]
use parking_lot::Mutex;
use parking_lot::RwLock;
use server::{AddressError, ServerProfile, ServerTarget, normalize_host};
use tsclient_rs::{
    AbortSignal, Client, ClientOptions, Error as ProtocolError, Identity, Logger, Resolver,
    ResolverOptions, SrvLookupFn, SrvRecord,
};

/// Android 在系统 DNS 列表为空或查询异常时使用的备用公共上游。
pub const ANDROID_FALLBACK_DNS: &[IpAddr] = &[
    IpAddr::V4(Ipv4Addr::new(223, 5, 5, 5)),
    IpAddr::V4(Ipv4Addr::new(1, 1, 1, 1)),
];

#[cfg(target_os = "android")]
const ANDROID_DNS_TIMEOUT: Duration = Duration::from_secs(2);

#[cfg(not(target_os = "android"))]
const DESKTOP_DNS_TIMEOUT: Duration = Duration::from_secs(2);

#[cfg(not(target_os = "android"))]
const DESKTOP_DNS_MAX_ATTEMPTS: usize = 2;

#[cfg(not(target_os = "android"))]
fn bound_desktop_resolver_opts(opts: &mut ResolverOpts) {
    if opts.timeout > DESKTOP_DNS_TIMEOUT {
        opts.timeout = DESKTOP_DNS_TIMEOUT;
    }
    if opts.attempts > DESKTOP_DNS_MAX_ATTEMPTS {
        opts.attempts = DESKTOP_DNS_MAX_ATTEMPTS;
    }
}

static ANDROID_DNS_SERVERS: OnceLock<RwLock<Vec<IpAddr>>> = OnceLock::new();

fn android_dns_store() -> &'static RwLock<Vec<IpAddr>> {
    ANDROID_DNS_SERVERS.get_or_init(|| RwLock::new(Vec::new()))
}

#[cfg(target_os = "android")]
struct CachedAndroidResolver {
    ips: Vec<IpAddr>,
    resolver: TokioResolver,
}

#[cfg(target_os = "android")]
static ANDROID_SYSTEM_RESOLVER: OnceLock<Mutex<Option<CachedAndroidResolver>>> = OnceLock::new();

#[cfg(target_os = "android")]
static ANDROID_FALLBACK_RESOLVER: OnceLock<Result<TokioResolver, String>> = OnceLock::new();

fn is_usable_dns_ip(ip: IpAddr) -> bool {
    if ip.is_unspecified() || ip.is_multicast() {
        return false;
    }
    match ip {
        IpAddr::V4(_) => true,
        // 链路本地 IPv6（fe80::/10）没有有效作用域 ID 时无法路由，过滤掉以免拖慢解析。
        IpAddr::V6(v6) => (v6.segments()[0] & 0xffc0) != 0xfe80,
    }
}

/// 解析并保存由宿主网络栈同步过来的 DNS 服务器 IP 列表（仅 Android 生效）。
pub fn parse_dns_server_ips(servers: &[String]) -> Vec<IpAddr> {
    let mut parsed = Vec::new();
    for raw in servers {
        let trimmed = raw.trim();
        if let Ok(ip) = trimmed.parse::<IpAddr>()
            && is_usable_dns_ip(ip)
            && !parsed.contains(&ip)
        {
            parsed.push(ip);
        }
    }
    parsed
}

/// 更新 Android 当前活跃网络的 DNS 上游列表。
pub fn set_android_dns_servers(servers: &[String]) {
    let parsed = parse_dns_server_ips(servers);
    let mut guard = android_dns_store().write();
    if *guard != parsed {
        tracing::info!(target: "proto", servers = ?parsed, "updated Android DNS servers");
        *guard = parsed;
    }
}

/// 读取当前记录的 Android DNS 上游列表。
pub fn android_dns_servers() -> Vec<IpAddr> {
    android_dns_store().read().clone()
}

#[derive(Debug, thiserror::Error)]
pub enum ConnectError {
    #[error(transparent)]
    Address(#[from] AddressError),

    #[error("file transfer host {actual} does not match session host {expected}")]
    TransferHostMismatch { expected: String, actual: String },

    #[error("{0}")]
    Protocol(String),
}

/// 显式指定端口时跳过 `_ts3._udp` 游戏服 SRV，但放行 `_tsdns._tcp` 以保留 TSDNS `:$PORT`。
fn should_skip_srv(name: &str, explicit_port: bool) -> bool {
    explicit_port && name.to_ascii_lowercase().starts_with("_ts3._udp.")
}

enum SrvQueryError {
    NoRecords,
    Aborted(String),
    Failed(String),
}

fn map_srv_records(lookup: Lookup) -> Vec<SrvRecord> {
    lookup
        .answers()
        .iter()
        .filter_map(|record| {
            let RData::SRV(srv) = &record.data else {
                return None;
            };
            if srv.port == 0 {
                return None;
            }
            let target = srv.target.to_string();
            let name = target.trim_end_matches('.');
            if name.is_empty() {
                return None;
            }
            Some(SrvRecord {
                name: name.to_string(),
                port: srv.port,
                priority: srv.priority,
                weight: srv.weight,
            })
        })
        .collect()
}

async fn query_srv_with_abort(
    resolver: &TokioResolver,
    name: &str,
    signal: Option<&AbortSignal>,
) -> Result<Vec<SrvRecord>, SrvQueryError> {
    if let Some(sig) = signal
        && sig.is_aborted()
    {
        return Err(SrvQueryError::Aborted(
            sig.reason().unwrap_or_else(|| "aborted".to_string()),
        ));
    }

    let fut = resolver.srv_lookup(name.to_string());
    let outcome = match signal {
        Some(sig) => {
            tokio::select! {
                biased;
                _ = sig.wait_for_abort() => {
                    return Err(SrvQueryError::Aborted(
                        sig.reason().unwrap_or_else(|| "aborted".to_string()),
                    ));
                }
                res = fut => res,
            }
        }
        None => fut.await,
    };

    match outcome {
        Ok(lookup) => Ok(map_srv_records(lookup)),
        Err(err) if err.is_no_records_found() => Err(SrvQueryError::NoRecords),
        Err(err) => Err(SrvQueryError::Failed(err.to_string())),
    }
}

#[cfg(any(target_os = "android", test))]
fn build_upstream_resolver(
    upstreams: &[(IpAddr, u16)],
    timeout: Duration,
    use_tcp: bool,
) -> Result<TokioResolver, String> {
    let name_servers: Vec<NameServerConfig> = upstreams
        .iter()
        .copied()
        .map(|(ip, port)| {
            let mut udp = ConnectionConfig::udp();
            udp.port = port;
            let mut connections = vec![udp];
            if use_tcp {
                let mut tcp = ConnectionConfig::tcp();
                tcp.port = port;
                connections.push(tcp);
            }
            NameServerConfig::new(ip, true, connections)
        })
        .collect();
    let config = ResolverConfig::from_parts(None, Vec::new(), name_servers);
    let mut opts = ResolverOpts::default();
    opts.timeout = timeout;
    opts.attempts = 1;
    opts.try_tcp_on_error = use_tcp;
    opts.use_hosts_file = ResolveHosts::Never;
    TokioResolver::builder_with_config(config, TokioRuntimeProvider::default())
        .with_options(opts)
        .build()
        .map_err(|err| err.to_string())
}

#[cfg(any(target_os = "android", test))]
async fn query_srv_with_fallback(
    primary: Option<&TokioResolver>,
    fallback: &TokioResolver,
    name: &str,
    signal: Option<&AbortSignal>,
) -> Result<Vec<SrvRecord>, ProtocolError> {
    if let Some(resolver) = primary {
        match query_srv_with_abort(resolver, name, signal).await {
            Ok(records) => return Ok(records),
            Err(SrvQueryError::NoRecords) => return Ok(Vec::new()),
            Err(SrvQueryError::Aborted(reason)) => return Err(ProtocolError::Teamspeak(reason)),
            Err(SrvQueryError::Failed(err)) => {
                tracing::warn!(
                    target: "proto",
                    query = %name,
                    error = %err,
                    "system DNS SRV lookup failed; retrying fallback upstreams"
                );
            }
        }
    }

    match query_srv_with_abort(fallback, name, signal).await {
        Ok(records) => Ok(records),
        Err(SrvQueryError::NoRecords) => Ok(Vec::new()),
        Err(SrvQueryError::Aborted(reason)) => Err(ProtocolError::Teamspeak(reason)),
        Err(SrvQueryError::Failed(err)) => Err(ProtocolError::Teamspeak(err)),
    }
}

#[cfg(target_os = "android")]
fn android_system_resolver() -> Option<TokioResolver> {
    let ips = android_dns_servers();
    if ips.is_empty() {
        return None;
    }
    let cache = ANDROID_SYSTEM_RESOLVER.get_or_init(|| Mutex::new(None));
    let mut guard = cache.lock();
    if let Some(cached) = guard.as_ref()
        && cached.ips == ips
    {
        return Some(cached.resolver.clone());
    }
    let upstreams: Vec<(IpAddr, u16)> = ips.iter().copied().map(|ip| (ip, 53)).collect();
    let Ok(resolver) = build_upstream_resolver(&upstreams, ANDROID_DNS_TIMEOUT, true) else {
        return None;
    };
    *guard = Some(CachedAndroidResolver {
        ips,
        resolver: resolver.clone(),
    });
    Some(resolver)
}

#[cfg(target_os = "android")]
fn android_fallback_resolver() -> Result<&'static TokioResolver, String> {
    let upstreams: Vec<(IpAddr, u16)> = ANDROID_FALLBACK_DNS
        .iter()
        .copied()
        .map(|ip| (ip, 53))
        .collect();
    ANDROID_FALLBACK_RESOLVER
        .get_or_init(|| build_upstream_resolver(&upstreams, ANDROID_DNS_TIMEOUT, true))
        .as_ref()
        .map_err(Clone::clone)
}

#[cfg(target_os = "android")]
async fn lookup_android_srv(
    name: &str,
    signal: Option<&AbortSignal>,
) -> Result<Vec<SrvRecord>, ProtocolError> {
    let primary = android_system_resolver();
    let fallback = android_fallback_resolver().map_err(ProtocolError::Teamspeak)?;
    query_srv_with_fallback(primary.as_ref(), fallback, name, signal).await
}

#[cfg(not(target_os = "android"))]
async fn lookup_desktop_srv(
    name: &str,
    signal: Option<&AbortSignal>,
) -> Result<Vec<SrvRecord>, ProtocolError> {
    let Ok(mut builder) = TokioResolver::builder_tokio() else {
        return Ok(Vec::new());
    };
    bound_desktop_resolver_opts(builder.options_mut());
    let Ok(resolver) = builder.build() else {
        return Ok(Vec::new());
    };
    match query_srv_with_abort(&resolver, name, signal).await {
        Ok(records) => Ok(records),
        Err(SrvQueryError::NoRecords) => Ok(Vec::new()),
        Err(SrvQueryError::Aborted(reason)) => Err(ProtocolError::Teamspeak(reason)),
        Err(SrvQueryError::Failed(err)) => {
            tracing::warn!(
                target: "proto",
                query = %name,
                error = %err,
                "desktop SRV lookup failed"
            );
            Ok(Vec::new())
        }
    }
}

fn wrap_srv_filter(explicit_port: bool, inner: SrvLookupFn) -> SrvLookupFn {
    Arc::new(move |name, signal| {
        let inner = Arc::clone(&inner);
        Box::pin(async move {
            if should_skip_srv(&name, explicit_port) {
                return Ok(Vec::new());
            }
            inner(name, signal).await
        })
    })
}

fn build_srv_lookup(explicit_port: bool) -> Option<SrvLookupFn> {
    #[cfg(target_os = "android")]
    {
        let inner: SrvLookupFn = Arc::new(|name, signal| {
            Box::pin(async move { lookup_android_srv(&name, signal.as_ref()).await })
        });
        Some(wrap_srv_filter(explicit_port, inner))
    }
    #[cfg(not(target_os = "android"))]
    {
        if !explicit_port {
            return None;
        }
        let inner: SrvLookupFn = Arc::new(|name, signal| {
            Box::pin(async move { lookup_desktop_srv(&name, signal.as_ref()).await })
        });
        Some(wrap_srv_filter(true, inner))
    }
}

fn build_resolver(
    profile: &ServerProfile,
    http_client: Option<reqwest::Client>,
) -> Result<Resolver, ConnectError> {
    Resolver::with_options(ResolverOptions {
        nickname_lookup: true,
        resolve_srv: build_srv_lookup(profile.has_explicit_port()),
        http_client,
        ..ResolverOptions::default()
    })
    .map_err(|err| ConnectError::Protocol(err.to_string()))
}

/// 用档案构造协议库的建连参数，复用 `tsclient-rs` 的 Nickname、SRV、TSDNS 与双栈解析。
pub fn client_options(
    profile: &ServerProfile,
    logger: Arc<dyn Logger>,
    http_client: Option<reqwest::Client>,
) -> Result<ClientOptions, ConnectError> {
    let resolver = build_resolver(profile, http_client)?;
    Ok(ClientOptions {
        logger,
        resolver: Some(Box::new(resolver)),
        reconnect: None,
        nickname_lookup: true,
        server_password: profile.server_password.clone(),
        default_channel: profile.default_channel.clone(),
        default_channel_password: profile.default_channel_password.clone(),
        privilege_key: profile.privilege_key.clone(),
        meta_data: profile.meta_data.clone(),
        version: profile.version.clone(),
        platform: profile.platform.clone(),
        version_sign: None,
        ..ClientOptions::default()
    })
}

/// 构造待建连的协议客户端；地址解析与双栈建连由 `tsclient-rs` 在 `connect` 阶段执行。
pub fn client(
    identity: Identity,
    profile: &ServerProfile,
    nickname: &str,
    logger: Arc<dyn Logger>,
    http_client: Option<reqwest::Client>,
) -> Result<Client, ConnectError> {
    let target = profile.target()?;
    let options = client_options(profile, logger, http_client)?;
    Ok(Client::new(
        identity,
        target.authority(),
        nickname.to_string(),
        options,
    ))
}

/// 文件传输主机必须与会话主机一致，端口由服务器下发。
pub fn check_transfer_host(target: &ServerTarget, host: &str) -> Result<(), ConnectError> {
    let expected = normalize_host(&target.host);
    let actual = normalize_host(host);
    if expected == actual {
        return Ok(());
    }
    if let (Ok(expected_ip), Ok(actual_ip)) = (expected.parse::<IpAddr>(), actual.parse::<IpAddr>())
        && expected_ip == actual_ip
    {
        return Ok(());
    }
    Err(ConnectError::TransferHostMismatch { expected, actual })
}

#[cfg(test)]
mod tests {
    use super::*;
    use server::ServerRegistry;
    use std::net::SocketAddr;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::{TcpListener, UdpSocket};
    use tsclient_rs::AddrResolver;

    fn profile(address: &str) -> ServerProfile {
        ServerRegistry::new()
            .register("home", address)
            .expect("the profile should be registrable")
    }

    fn encode_dns_name(name: &str) -> Vec<u8> {
        let mut out = Vec::new();
        for label in name.trim_end_matches('.').split('.') {
            out.push(label.len() as u8);
            out.extend_from_slice(label.as_bytes());
        }
        out.push(0);
        out
    }

    enum MockDnsAnswer {
        Srv {
            priority: u16,
            weight: u16,
            port: u16,
            target: String,
        },
        NxDomain,
        Drop,
    }

    async fn spawn_mock_srv_dns(
        answer: MockDnsAnswer,
    ) -> (SocketAddr, Arc<AtomicUsize>, tokio::task::JoinHandle<()>) {
        let socket = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let addr = socket.local_addr().unwrap();
        let calls = Arc::new(AtomicUsize::new(0));
        let calls_ref = Arc::clone(&calls);
        let handle = tokio::spawn(async move {
            let mut buf = [0u8; 512];
            while let Ok((len, peer)) = socket.recv_from(&mut buf).await {
                calls_ref.fetch_add(1, Ordering::SeqCst);
                if len < 12 {
                    continue;
                }
                let mut pos = 12;
                while pos < len && buf[pos] != 0 {
                    pos = pos.saturating_add(1 + buf[pos] as usize);
                }
                let question_end = pos + 1 + 4;
                if question_end > len {
                    continue;
                }
                match &answer {
                    MockDnsAnswer::Drop => continue,
                    MockDnsAnswer::NxDomain => {
                        let mut resp = Vec::with_capacity(question_end);
                        resp.extend_from_slice(&buf[..2]);
                        // QR=1, RD=1, RA=1, RCODE=3 (NXDOMAIN)
                        resp.extend_from_slice(&[0x81, 0x83]);
                        resp.extend_from_slice(&[0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]);
                        resp.extend_from_slice(&buf[12..question_end]);
                        let _ = socket.send_to(&resp, peer).await;
                    }
                    MockDnsAnswer::Srv {
                        priority,
                        weight,
                        port,
                        target,
                    } => {
                        let encoded_target = encode_dns_name(target);
                        let rdlen = (6 + encoded_target.len()) as u16;
                        let mut resp = Vec::with_capacity(question_end + 12 + rdlen as usize);
                        resp.extend_from_slice(&buf[..2]);
                        resp.extend_from_slice(&[0x81, 0x80]);
                        resp.extend_from_slice(&[0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00]);
                        resp.extend_from_slice(&buf[12..question_end]);
                        // Pointer to QNAME, TYPE SRV (33), CLASS IN (1), TTL 0
                        resp.extend_from_slice(&[0xC0, 0x0C, 0x00, 0x21, 0x00, 0x01]);
                        resp.extend_from_slice(&[0x00, 0x00, 0x00, 0x00]);
                        resp.extend_from_slice(&rdlen.to_be_bytes());
                        resp.extend_from_slice(&priority.to_be_bytes());
                        resp.extend_from_slice(&weight.to_be_bytes());
                        resp.extend_from_slice(&port.to_be_bytes());
                        resp.extend_from_slice(&encoded_target);
                        let _ = socket.send_to(&resp, peer).await;
                    }
                }
            }
        });
        (addr, calls, handle)
    }

    #[test]
    fn parse_dns_server_ips_filters_link_local_and_dedups() {
        let parsed = parse_dns_server_ips(&[
            "fe80::667:61ff:feb4:1b18%wlan0".into(),
            "fe80::1".into(),
            "0.0.0.0".into(),
            "223.6.6.6".into(),
            " 223.6.6.6 ".into(),
            "119.29.29.29".into(),
            "2400:3200::1".into(),
        ]);
        assert_eq!(
            parsed,
            vec![
                IpAddr::V4(Ipv4Addr::new(223, 6, 6, 6)),
                IpAddr::V4(Ipv4Addr::new(119, 29, 29, 29)),
                IpAddr::V6("2400:3200::1".parse().unwrap()),
            ]
        );
    }

    #[test]
    fn transfer_host_must_match_session_host_for_domain_ipv4_and_ipv6() {
        let domain_target = ServerTarget {
            host: "ts.example.com".into(),
            port: 9987,
        };
        assert!(check_transfer_host(&domain_target, "TS.Example.COM.").is_ok());
        assert!(matches!(
            check_transfer_host(&domain_target, "evil.net"),
            Err(ConnectError::TransferHostMismatch { .. })
        ));

        let ipv4_target = ServerTarget {
            host: "203.0.113.10".into(),
            port: 9987,
        };
        assert!(check_transfer_host(&ipv4_target, "203.0.113.10").is_ok());
        assert!(matches!(
            check_transfer_host(&ipv4_target, "203.0.113.11"),
            Err(ConnectError::TransferHostMismatch { .. })
        ));

        let ipv6_target = ServerTarget {
            host: "2001:db8::1".into(),
            port: 9987,
        };
        assert!(check_transfer_host(&ipv6_target, "[2001:db8::1]").is_ok());
        assert!(
            check_transfer_host(&ipv6_target, "2001:0DB8:0000:0000:0000:0000:0000:0001").is_ok()
        );
        assert!(matches!(
            check_transfer_host(&ipv6_target, "2001:db8::2"),
            Err(ConnectError::TransferHostMismatch { .. })
        ));
    }

    #[test]
    fn client_options_enables_nickname_lookup_and_forwards_optional_fields() {
        let mut prof = profile("ts.example.com:9987");
        prof.server_password = Some("plain-server-pw".into());
        prof.default_channel = Some("Lobby".into());
        prof.default_channel_password = Some("plain-channel-pw".into());
        prof.privilege_key = Some("priv-key".into());
        prof.meta_data = Some("meta=1".into());
        prof.version = Some("FlSpeak-Custom".into());
        prof.platform = Some("macOS".into());

        let options = client_options(&prof, Arc::new(tsclient_rs::noopLogger), None).unwrap();
        assert!(options.reconnect.is_none());
        assert!(options.resolver.is_some());
        assert!(options.nickname_lookup);
        assert_eq!(options.server_password.as_deref(), Some("plain-server-pw"));
        assert_eq!(options.default_channel.as_deref(), Some("Lobby"));
        assert_eq!(
            options.default_channel_password.as_deref(),
            Some("plain-channel-pw")
        );
        assert_eq!(options.privilege_key.as_deref(), Some("priv-key"));
        assert_eq!(options.meta_data.as_deref(), Some("meta=1"));
        assert_eq!(options.version.as_deref(), Some("FlSpeak-Custom"));
        assert_eq!(options.platform.as_deref(), Some("macOS"));
        assert!(options.version_sign.is_none());
    }

    #[test]
    fn client_accepts_bare_nickname_official_domain_and_ipv6_profiles() {
        let identity = tsclient_rs::generate_identity(0);
        for addr in [
            "myclan",
            "voice.teamspeak.com",
            "[::1]:9987",
            "[2001:0db8::1]:10005",
        ] {
            let prof = profile(addr);
            assert!(
                client(
                    identity.clone(),
                    &prof,
                    "FlSpeak",
                    Arc::new(tsclient_rs::noopLogger),
                    None,
                )
                .is_ok(),
                "{addr}"
            );
        }
    }

    #[tokio::test]
    async fn bare_nickname_resolves_through_tsclient_resolver() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server_task = tokio::spawn(async move {
            let (mut stream, _) = listener.accept().await.unwrap();
            let mut req = [0u8; 1024];
            let n = stream.read(&mut req).await.unwrap();
            let text = String::from_utf8_lossy(&req[..n]);
            assert!(text.starts_with("GET /lookup?name=myclan "));
            let body = "203.0.113.10:10020\n";
            let resp = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len()
            );
            stream.write_all(resp.as_bytes()).await.unwrap();
        });

        let http_client = reqwest::Client::builder()
            .no_proxy()
            .timeout(Duration::from_secs(3))
            .build()
            .unwrap();
        let resolver = Resolver::with_options(ResolverOptions {
            nickname_lookup: true,
            nickname_service: Some(format!("http://{addr}/lookup")),
            http_client: Some(http_client),
            ..ResolverOptions::default()
        })
        .unwrap();

        let prof = profile("myclan");
        let target = prof.target().unwrap();
        let resolved = resolver.resolve(&target.authority(), None).await.unwrap();
        assert_eq!(resolved[0].addr, "203.0.113.10:10020");
        server_task.await.unwrap();
    }

    #[tokio::test]
    async fn explicit_port_skips_ts3_srv_while_allowing_tsdns_srv_port_substitution() {
        let tsdns_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let tsdns_addr = tsdns_listener.local_addr().unwrap();
        let tsdns_task = tokio::spawn(async move {
            let (mut stream, _) = tsdns_listener.accept().await.unwrap();
            let mut buf = [0u8; 256];
            let n = stream.read(&mut buf).await.unwrap();
            assert_eq!(String::from_utf8_lossy(&buf[..n]), "ts.example.com\n");
            stream
                .write_all(b"voice.example.com:$PORT\n")
                .await
                .unwrap();
        });

        let ts3_calls = Arc::new(AtomicUsize::new(0));
        let tsdns_calls = Arc::new(AtomicUsize::new(0));
        let inner: SrvLookupFn = Arc::new({
            let ts3_calls = Arc::clone(&ts3_calls);
            let tsdns_calls = Arc::clone(&tsdns_calls);
            move |name, _signal| {
                let ts3_calls = Arc::clone(&ts3_calls);
                let tsdns_calls = Arc::clone(&tsdns_calls);
                Box::pin(async move {
                    if name.starts_with("_ts3._udp.") {
                        ts3_calls.fetch_add(1, Ordering::SeqCst);
                        return Ok(vec![SrvRecord {
                            name: "srv-target.example.com".into(),
                            port: 19999,
                            priority: 0,
                            weight: 10,
                        }]);
                    }
                    if name == "_tsdns._tcp.ts.example.com" {
                        tsdns_calls.fetch_add(1, Ordering::SeqCst);
                        return Ok(vec![SrvRecord {
                            name: tsdns_addr.ip().to_string(),
                            port: tsdns_addr.port(),
                            priority: 0,
                            weight: 10,
                        }]);
                    }
                    Ok(Vec::new())
                })
            }
        });

        let explicit = profile("ts.example.com:10005");
        assert!(explicit.has_explicit_port());
        let resolver_explicit = Resolver::with_options(ResolverOptions {
            nickname_lookup: true,
            resolve_srv: Some(wrap_srv_filter(true, Arc::clone(&inner))),
            ..ResolverOptions::default()
        })
        .unwrap();
        let resolved = resolver_explicit
            .resolve(&explicit.target().unwrap().authority(), None)
            .await
            .unwrap();
        assert_eq!(resolved[0].addr, "voice.example.com:10005");
        assert_eq!(ts3_calls.load(Ordering::SeqCst), 0);
        assert_eq!(tsdns_calls.load(Ordering::SeqCst), 1);
        tsdns_task.await.unwrap();

        let implicit = profile("ts.example.com");
        assert!(!implicit.has_explicit_port());
        let resolver_implicit = Resolver::with_options(ResolverOptions {
            nickname_lookup: true,
            resolve_srv: Some(wrap_srv_filter(false, inner)),
            ..ResolverOptions::default()
        })
        .unwrap();
        let via_srv = resolver_implicit
            .resolve(&implicit.target().unwrap().authority(), None)
            .await
            .unwrap();
        assert_eq!(via_srv[0].addr, "srv-target.example.com:19999");
        assert_eq!(ts3_calls.load(Ordering::SeqCst), 1);
    }

    #[tokio::test]
    async fn android_srv_uses_injected_dns_and_falls_back_only_on_transport_error() {
        let (primary_ok_addr, primary_ok_calls, primary_ok_task) =
            spawn_mock_srv_dns(MockDnsAnswer::Srv {
                priority: 10,
                weight: 5,
                port: 10010,
                target: "primary.example.test.".into(),
            })
            .await;
        let (fallback_addr, fallback_calls, fallback_task) =
            spawn_mock_srv_dns(MockDnsAnswer::Srv {
                priority: 10,
                weight: 5,
                port: 10020,
                target: "fallback.example.test.".into(),
            })
            .await;
        let fallback = build_upstream_resolver(
            &[(fallback_addr.ip(), fallback_addr.port())],
            Duration::from_millis(500),
            false,
        )
        .unwrap();

        // 1. Primary succeeds: fallback is not queried.
        let primary_ok = build_upstream_resolver(
            &[(primary_ok_addr.ip(), primary_ok_addr.port())],
            Duration::from_millis(500),
            false,
        )
        .unwrap();
        let records = query_srv_with_fallback(
            Some(&primary_ok),
            &fallback,
            "_ts3._udp.ok.example.test",
            None,
        )
        .await
        .unwrap();
        assert_eq!(records.len(), 1);
        assert_eq!(records[0].name, "primary.example.test");
        assert_eq!(records[0].port, 10010);
        assert_eq!(primary_ok_calls.load(Ordering::SeqCst), 1);
        assert_eq!(fallback_calls.load(Ordering::SeqCst), 0);

        // 2. Primary returns authoritative NXDOMAIN: returns empty without touching fallback.
        let (primary_nx_addr, primary_nx_calls, primary_nx_task) =
            spawn_mock_srv_dns(MockDnsAnswer::NxDomain).await;
        let primary_nx = build_upstream_resolver(
            &[(primary_nx_addr.ip(), primary_nx_addr.port())],
            Duration::from_millis(500),
            false,
        )
        .unwrap();
        let empty = query_srv_with_fallback(
            Some(&primary_nx),
            &fallback,
            "_ts3._udp.missing.example.test",
            None,
        )
        .await
        .unwrap();
        assert!(empty.is_empty());
        assert_eq!(primary_nx_calls.load(Ordering::SeqCst), 1);
        assert_eq!(fallback_calls.load(Ordering::SeqCst), 0);

        // 3. Primary drops packets (timeout): retries fallback upstream.
        let (primary_drop_addr, _, primary_drop_task) =
            spawn_mock_srv_dns(MockDnsAnswer::Drop).await;
        let primary_drop = build_upstream_resolver(
            &[(primary_drop_addr.ip(), primary_drop_addr.port())],
            Duration::from_millis(150),
            false,
        )
        .unwrap();
        let retried = query_srv_with_fallback(
            Some(&primary_drop),
            &fallback,
            "_ts3._udp.retry.example.test",
            None,
        )
        .await
        .unwrap();
        assert_eq!(retried.len(), 1);
        assert_eq!(retried[0].name, "fallback.example.test");
        assert_eq!(retried[0].port, 10020);
        assert_eq!(fallback_calls.load(Ordering::SeqCst), 1);

        // 4. Empty injected DNS list: queries fallback directly.
        let direct_fallback =
            query_srv_with_fallback(None, &fallback, "_ts3._udp.empty-list.example.test", None)
                .await
                .unwrap();
        assert_eq!(direct_fallback[0].name, "fallback.example.test");
        assert_eq!(fallback_calls.load(Ordering::SeqCst), 2);

        primary_ok_task.abort();
        primary_nx_task.abort();
        primary_drop_task.abort();
        fallback_task.abort();
    }

    #[cfg(not(target_os = "android"))]
    #[test]
    fn bound_desktop_resolver_opts_clamps_timeout_and_attempts_without_changing_strategy() {
        use hickory_resolver::config::LookupIpStrategy;

        let mut defaults = ResolverOpts::default();
        defaults.timeout = Duration::from_secs(10);
        defaults.attempts = 4;
        defaults.ip_strategy = LookupIpStrategy::Ipv4thenIpv6;

        bound_desktop_resolver_opts(&mut defaults);
        assert_eq!(defaults.timeout, DESKTOP_DNS_TIMEOUT);
        assert_eq!(defaults.attempts, DESKTOP_DNS_MAX_ATTEMPTS);
        assert_eq!(defaults.ip_strategy, LookupIpStrategy::Ipv4thenIpv6);

        let mut tighter = ResolverOpts::default();
        tighter.timeout = Duration::from_secs(1);
        tighter.attempts = 1;
        bound_desktop_resolver_opts(&mut tighter);
        assert_eq!(tighter.timeout, Duration::from_secs(1));
        assert_eq!(tighter.attempts, 1);
    }
}
