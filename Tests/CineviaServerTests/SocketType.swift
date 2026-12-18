#if canImport(Darwin)
import Darwin
let tcpSocketType = SOCK_STREAM
#elseif canImport(Glibc)
import Glibc
let tcpSocketType = Int32(SOCK_STREAM.rawValue)   // Glibc: Enum __socket_type
#elseif canImport(Musl)
import Musl
let tcpSocketType = SOCK_STREAM
#endif
