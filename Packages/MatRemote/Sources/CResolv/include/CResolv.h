#ifndef CRESOLV_H
#define CRESOLV_H

/// Asks the network's DNS servers ITSELF (libresolv: plain UDP to the servers of the system's configuration, with its search domains), not the
/// system's resolver. iOS sends every name under ".local" only by multicast DNS – a router's search domain "Schmoldt.local" makes
/// "pc-terminal.schmoldt.local" unanswerable there, while the router's DNS server knows it (as Microsoft's RDP client finds it).
///
/// `name`: as typed ("pc-terminal" gets the search domains). Writes the first IPv4 address into `address` and returns 1; 0 when no server knew
/// it; -1 when no resolver configuration could be read. `servers` gets the DNS servers asked, comma-separated (for the message), when not NULL.
int matgate_unicast_ipv4(const char *name, char *address, int addressLength, char *servers, int serversLength);

#endif
