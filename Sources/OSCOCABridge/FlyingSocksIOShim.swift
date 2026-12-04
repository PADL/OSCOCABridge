//
// Copyright (c) 2025 PADL Software Pty Ltd
//
// Licensed under the Apache License, Version 2.0 (the License);
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an 'AS IS' BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//

#if !os(Linux)

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import SocketAddress
import SystemPackage

/// Binding to an interface needs Linux's `SO_BINDTODEVICE`: elsewhere `interfaceName` fails
/// with `Errno.notSupported`.
func udpEventLoop(
  address: any SocketAddress,
  interfaceName: String? = nil,
  with bridge: OSCOCABridge
) async throws {
  guard interfaceName == nil else { throw Errno.notSupported }
  try await udpEventLoop(address: address.asStorage(), with: bridge)
}

#endif
