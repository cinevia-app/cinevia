#if canImport(Darwin)
import Darwin
let tcpSocketTyp = SOCK_STREAM
#elseif canImport(Glibc)
import Glibc
let tcpSocketTyp = Int32(SOCK_STREAM.rawValue)   // Glibc: Enum __socket_type
#elseif canImport(Musl)
import Musl
let tcpSocketTyp = SOCK_STREAM
#endif
