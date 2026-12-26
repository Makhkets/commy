/// The port and scope of a mixed HTTP and SOCKS listener the core started.
///
/// A loopback listener uses private credentials. They never enter status.
typedef LocalProxyListener = ({int port, bool shared});
