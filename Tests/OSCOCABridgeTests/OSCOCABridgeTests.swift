//
// Copyright (c) 2026 PADL Software Pty Ltd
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

#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import OSCOCABridge
import SocketAddress
import SwiftOCA
@_spi(SwiftOCAPrivate)
import SwiftOCADevice
import SwiftOSCCore
import SystemPackage
import XCTest

final class OSCAddressTests: XCTestCase {
  func testDottedLeafIsAlwaysAMethodID() {
    XCTAssertEqual(OSCOCAAddressLeaf("4.2"), .methodID(OcaMethodID("4.2")))
    // a dotted property ID is not a thing: it is the method with that ID
    XCTAssertEqual(OSCOCAAddressLeaf("4.1"), .methodID(OcaMethodID("4.1")))
  }

  func testAES70NotationLeaves() {
    XCTAssertEqual(OSCOCAAddressLeaf("4m2"), .methodID(OcaMethodID("4.2")))
    XCTAssertEqual(OSCOCAAddressLeaf("4p1"), .propertyID(OcaPropertyID("4.1")))
    XCTAssertEqual(OSCOCAAddressLeaf("04p01"), .propertyID(OcaPropertyID("4.1")))
    XCTAssertEqual(OSCOCAAddressLeaf("03m02"), .methodID(OcaMethodID("3.2")))
  }

  func testNamesAreNotIDs() {
    for name in [
      "gain",
      "mute",
      "pan",
      "setGain",
      "p",
      "m",
      "4",
      "4p",
      "p1",
      "4.x",
      "4m2m",
      "Gain",
    ] {
      XCTAssertEqual(OSCOCAAddressLeaf(name), .name(name), name)
    }
  }

  func testRequests() throws {
    guard case let .member(rolePath, leaf) = try OSCOCARequest(OSCMessage("/Block/Gain/gain"))
    else { return XCTFail() }
    XCTAssertEqual(rolePath, ["Block", "Gain"])
    XCTAssertEqual(leaf, .name("gain"))

    guard case let .subscribe(patterns, port) = try OSCOCARequest(OSCMessage(
      "/subscribe",
      values: ["/Block/Gain/gain", "/Block/*/state", Int32(9001)]
    )) else { return XCTFail() }
    XCTAssertEqual(patterns, ["/Block/Gain/gain", "/Block/*/state"])
    XCTAssertEqual(port, 9001)

    guard case let .unsubscribe(patterns, port) = try OSCOCARequest(OSCMessage("/unsubscribe"))
    else { return XCTFail() }
    XCTAssertEqual(patterns, [])
    XCTAssertNil(port)

    XCTAssertThrowsError(try OSCOCARequest(OSCMessage("/gain")))
    XCTAssertThrowsError(try OSCOCARequest(OSCMessage("/subscribe", values: [Float(1)])))
  }
}

final class OSCValueBridgeTests: XCTestCase {
  func testOCAToOSC() throws {
    XCTAssertEqual(try OSCValueBridge.oscValues(from: Float(-6)) as? [Float], [-6])
    XCTAssertEqual(try OSCValueBridge.oscValues(from: true) as? [Bool], [true])
    XCTAssertEqual(try OSCValueBridge.oscValues(from: UInt8(7)) as? [Int32], [7])
    XCTAssertEqual(try OSCValueBridge.oscValues(from: UInt32.max) as? [Int64], [Int64(UInt32.max)])
    // beyond Int64, so as a blob rather than clamped
    XCTAssertTrue(try OSCValueBridge.oscValues(from: UInt64.max).first is Data)
    XCTAssertEqual(try OSCValueBridge.oscValues(from: OcaMuteState.unmuted) as? [Int32], [2])
    XCTAssertEqual(try OSCValueBridge.oscValues(from: "label") as? [String], ["label"])
    XCTAssertEqual(
      try OSCValueBridge.oscValues(from: OcaVector2D<OcaInt32>(x: 1, y: 2)) as? [Int32],
      [1, 2]
    )
  }

  func testOSCToOCA() throws {
    XCTAssertEqual(try OSCValueBridge.value(Float.self, from: [Int32(-6)]), -6)
    XCTAssertEqual(try OSCValueBridge.value(UInt8.self, from: [Float(3)]), 3)
    XCTAssertEqual(try OSCValueBridge.value(Bool.self, from: [Int32(1)]), true)
    XCTAssertEqual(try OSCValueBridge.value(OcaMuteState.self, from: [Int32(1)]), .muted)
    XCTAssertEqual(
      try OSCValueBridge.value(OcaVector2D<OcaInt32>.self, from: [Int32(1), Int32(2)]),
      OcaVector2D(x: 1, y: 2)
    )
  }

  func testOutOfRange() {
    XCTAssertThrowsError(try OSCValueBridge.value(UInt8.self, from: [Int32(256)]))
    XCTAssertThrowsError(try OSCValueBridge.value(UInt8.self, from: [Int32(-1)]))
    XCTAssertThrowsError(try OSCValueBridge.value(OcaMuteState.self, from: [Int32(3)]))
    XCTAssertThrowsError(try OSCValueBridge.value(UInt8.self, from: [Float.nan]))
  }
}

/// What the bridge sends, as it would go out of its socket.
private actor Outbox {
  private(set) var messages = [(destination: String, message: OSCMessage)]()

  func append(_ data: Data, to destination: AnySocketAddress) {
    guard let packet = try? OSCPacket(from: data), case let .message(message) = packet else {
      return
    }
    messages.append(((try? destination.presentationAddress) ?? "?", message))
  }

  func messages(
    count: Int,
    timeout: Duration = .seconds(2)
  ) async -> [(destination: String, message: OSCMessage)] {
    let deadline = ContinuousClock.now + timeout
    while messages.count < count, ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return messages
  }

  func messages(
    until isComplete: ([(destination: String, message: OSCMessage)]) -> Bool,
    timeout: Duration = .seconds(2)
  ) async -> [(destination: String, message: OSCMessage)] {
    let deadline = ContinuousClock.now + timeout
    while !isComplete(messages), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return messages
  }

  func removeAll() { messages.removeAll() }
}

/// An actuator with a settable vector property, which the library's classes lack.
@OcaDeviceClass
private final class XYActuator: SwiftOCADevice.OcaActuator {
  override class var classID: OcaClassID { OcaClassID(parent: super.classID, 65001) }

  @OcaVectorDeviceProperty(
    xPropertyID: OcaPropertyID("5.1"),
    yPropertyID: OcaPropertyID("5.2"),
    getMethodID: OcaMethodID("5.1"),
    setMethodID: OcaMethodID("5.2")
  )
  var position = OcaVector2D<OcaInt32>(x: 0, y: 0)
}

/// The shared device, initialised once for every test class: initialising it again would
/// replace its root block, and the objects of the class that initialised it first with it.
enum SharedDevice {
  static let initialized = Task { @OcaDevice in
    try await OcaDevice.shared.initializeDefaultObjects()
  }
}

/// The device's objects, made once: the shared device is the only one there is.
private enum TestDevice {
  static let objects = Task { @OcaDevice in
    let device = OcaDevice.shared
    try await SharedDevice.initialized.value
    let block = try await SwiftOCADevice.OcaBlock<SwiftOCADevice.OcaWorker>(
      role: "Block",
      deviceDelegate: device
    )
    let gain = try await SwiftOCADevice.OcaGain(
      role: "Gain",
      deviceDelegate: device,
      addToRootBlock: false
    )
    try await block.add(actionObject: gain)
    let mute = try await SwiftOCADevice.OcaMute(
      role: "Mute",
      deviceDelegate: device,
      addToRootBlock: false
    )
    try await block.add(actionObject: mute)
    let xy = try await XYActuator(role: "XY", deviceDelegate: device, addToRootBlock: false)
    try await block.add(actionObject: xy)
    // a role that cannot be part of an OSC address
    let spaced = try await SwiftOCADevice.OcaGain(
      role: "Ch 1",
      deviceDelegate: device,
      addToRootBlock: false
    )
    try await block.add(actionObject: spaced)
  }
}

final class OSCOCABridgeDeviceTests: XCTestCase {
  private var device: OcaDevice!
  private var bridge: OSCOCABridge!
  private var outbox: Outbox!

  private let client = try! AnySocketAddress(
    family: sa_family_t(AF_INET),
    presentationAddress: "127.0.0.1:9000"
  )
  private let otherClient = try! AnySocketAddress(
    family: sa_family_t(AF_INET),
    presentationAddress: "127.0.0.1:9100"
  )

  override func setUp() async throws {
    try await TestDevice.objects.value
    device = OcaDevice.shared

    let outbox = Outbox()
    self.outbox = outbox
    bridge = OSCOCABridge(address: client)
    await bridge.startOutbound()
    await bridge._startDraining(with: { data, destination in
      await outbox.append(data, to: destination)
    })
  }

  override func tearDown() async throws {
    await bridge.stop()
  }

  private func send(_ message: OSCMessage, from source: AnySocketAddress? = nil) async throws {
    try await bridge._handle(message: message.rawData(), from: source ?? client)
  }

  private func object(at rolePath: OcaNamePath) async throws -> SwiftOCADevice.OcaRoot {
    let oNo = try await device.rootBlock.findActionObjectsByRolePath(
      searchPath: rolePath,
      resultFlags: .oNo,
      from: bridge
    ).first?.oNo
    return try await XCTUnwrapAsync(device.resolve(objectNumber: XCTUnwrap(oNo)))
  }

  func testLeafResolutionOrder() async throws {
    let gain = try await object(at: ["Block", "Gain"])

    func member(_ leaf: String) async -> String? {
      switch await gain.oscMember(for: OSCOCAAddressLeaf(leaf)) {
      case let .method(methodID): "method \(methodID)"
      case let .property(descriptor): "property \(descriptor.name)"
      case nil: nil
      }
    }

    let gainMember = await member("gain")
    let gainByIDMember = await member("4p1")
    let setterByID = await member("4.2")
    let setterByAES70ID = await member("4m2")
    let setterByName = await member("setGain")
    let getterByName = await member("getGain")
    let wrongCase = await member("Gain")
    let unknown = await member("volume")
    XCTAssertEqual(gainMember, "property gain")
    XCTAssertEqual(gainByIDMember, "property gain")
    XCTAssertEqual(setterByID, "method 4.2")
    XCTAssertEqual(setterByAES70ID, "method 4.2")
    XCTAssertEqual(setterByName, "method 4.2")
    XCTAssertEqual(getterByName, "method 4.1")
    XCTAssertNil(wrongCase)
    XCTAssertNil(unknown)
  }

  func testGetAndSet() async throws {
    try await send(OSCMessage("/Block/Gain/gain", values: [Float(-6)]))
    try await send(OSCMessage("/Block/Gain/gain"))
    try await send(OSCMessage("/Block/Gain/4p1"))

    let messages = await outbox.messages(count: 2)
    XCTAssertEqual(messages.map(\.message.addressPattern.stringValue), [
      "/Block/Gain/gain",
      "/Block/Gain/4p1",
    ])
    XCTAssertEqual(messages.map { $0.message.values as? [Float] }, [[-6], [-6]])
    XCTAssertEqual(messages.first?.destination, "127.0.0.1:9000")
  }

  func testLegacyMethodInvocation() async throws {
    try await send(OSCMessage("/Block/Gain/4.2", values: [Float(-3)]))
    try await send(OSCMessage("/Block/Gain/setGain", values: [Float(-4)]))
    try await send(OSCMessage("/Block/Gain/gain"))

    let messages = await outbox.messages(count: 1)
    XCTAssertEqual(messages.map { $0.message.values as? [Float] }, [[-4]])
  }

  func testMuteIsBoolean() async throws {
    try await send(OSCMessage("/Block/Mute/state", values: [false]))
    try await send(OSCMessage("/Block/Mute/state"))
    try await send(OSCMessage("/Block/Mute/state", values: [true]))
    try await send(OSCMessage("/Block/Mute/state"))
    // as any Boolean: what the bridge accepts for one, it accepts for a mute
    try await send(OSCMessage("/Block/Mute/state", values: [Double(0)]))
    try await send(OSCMessage("/Block/Mute/state"))
    try await send(OSCMessage("/Block/Mute/state", values: [Int64(1)]))
    try await send(OSCMessage("/Block/Mute/state"))

    let messages = await outbox.messages(count: 4)
    XCTAssertEqual(
      messages.map { $0.message.values as? [Bool] },
      [[false], [true], [false], [true]]
    )
  }

  func testErrors() async throws {
    try await send(OSCMessage("/Block/Gain/volume", values: [Float(0)]))
    try await send(OSCMessage("/Block/Nothing/gain"))
    try await send(OSCMessage("/Block/Gain/gain", values: [Float(100)]))

    let messages = await outbox.messages(count: 3)
    XCTAssertEqual(
      messages.map(\.message.addressPattern.stringValue),
      ["/error", "/error", "/error"]
    )
    XCTAssertEqual(messages.first?.message.values.first as? String, "/Block/Gain/volume")
  }

  func testSubscriptionSendsCurrentValueThenChanges() async throws {
    try await send(OSCMessage("/subscribe", values: ["/Block/Gain/gain", Int32(9001)]))
    var messages = await outbox.messages(count: 1)
    XCTAssertEqual(messages.map(\.destination), ["127.0.0.1:9001"])
    XCTAssertEqual(messages.map(\.message.addressPattern.stringValue), ["/Block/Gain/gain"])
    await outbox.removeAll()

    // a change made by another peer, by property ID, is sent as subscribed
    try await send(OSCMessage("/Block/Gain/4p1", values: [Float(-12)]), from: otherClient)
    messages = await outbox.messages(count: 1)
    XCTAssertEqual(messages.map(\.destination), ["127.0.0.1:9001"])
    XCTAssertEqual(messages.map(\.message.addressPattern.stringValue), ["/Block/Gain/gain"])
    XCTAssertEqual(messages.map { $0.message.values as? [Float] }, [[-12]])
    await outbox.removeAll()

    try await send(OSCMessage("/unsubscribe", values: [Int32(9001)]))
    try await send(OSCMessage("/Block/Gain/gain", values: [Float(-1)]), from: otherClient)
    messages = await outbox.messages(count: 1, timeout: .milliseconds(200))
    XCTAssertTrue(messages.isEmpty)
  }

  func testWildcardSubscription() async throws {
    try await send(OSCMessage("/subscribe", values: ["/Block/*/state", "/Block/Gain/4p*"]))
    let messages = await outbox.messages(count: 2)
    XCTAssertEqual(
      Set(messages.map(\.message.addressPattern.stringValue)),
      ["/Block/Mute/state", "/Block/Gain/4p1"]
    )
  }

  func testManagersAreAddressedByRole() async throws {
    try await send(OSCMessage("/DeviceManager/deviceName", values: ["OSC Test"]))
    try await send(OSCMessage("/DeviceManager/deviceName"))
    var messages = await outbox.messages(count: 1)
    XCTAssertEqual(messages.map { $0.message.values as? [String] }, [["OSC Test"]])
    await outbox.removeAll()

    // as are the properties a pattern matches
    try await send(OSCMessage("/subscribe", values: ["/Device*/device[N]ame", Int32(9001)]))
    messages = await outbox.messages(count: 1)
    XCTAssertEqual(
      messages.map(\.message.addressPattern.stringValue),
      ["/DeviceManager/deviceName"]
    )
    await outbox.removeAll()

    try await send(OSCMessage("/DeviceManager/deviceName", values: ["Renamed"]), from: otherClient)
    messages = await outbox.messages(count: 1)
    XCTAssertEqual(messages.map(\.destination), ["127.0.0.1:9001"])
    XCTAssertEqual(messages.map { $0.message.values as? [String] }, [["Renamed"]])
  }

  func testSubscribeToEverything() async throws {
    let expected: Set = ["/Block/Gain/gain", "/Block/Mute/state"]
    try await send(OSCMessage("/subscribe"))
    let messages = await outbox.messages(until: {
      expected.isSubset(of: $0.map(\.message.addressPattern.stringValue))
    })
    let addresses = Set(messages.map(\.message.addressPattern.stringValue))
    XCTAssertTrue(addresses.contains("/Block/Gain/gain"))
    XCTAssertTrue(addresses.contains("/Block/Mute/state"))
    // a role with a space is not found by a wildcard, as no address can name it
    XCTAssertFalse(addresses.contains("/Block/Ch 1/gain"))
  }

  func testARoleThatIsNotAnAddressPartIsStillNamedDirectly() async throws {
    try await send(OSCMessage("/Block/Ch 1/gain", values: [Float(-7)]))
    try await send(OSCMessage("/Block/Ch 1/gain"))
    let messages = await outbox.messages(count: 1)
    XCTAssertEqual(messages.map { $0.message.values as? [Float] }, [[-7]])
  }

  func testVectorPropertyConvertsEachComponent() async throws {
    try await send(OSCMessage("/subscribe", values: ["/Block/XY/position", Int32(9001)]))
    _ = await outbox.messages(count: 1)
    await outbox.removeAll()

    // floats are converted to the integer components, not reinterpreted
    try await send(
      OSCMessage("/Block/XY/position", values: [Float(3), Float(4)]),
      from: otherClient
    )
    try await send(OSCMessage("/Block/XY/position"))
    let messages = await outbox.messages(count: 2)
    // one change message for the two component events, then the reply to the get
    XCTAssertEqual(messages.map(\.destination), ["127.0.0.1:9001", "127.0.0.1:9000"])
    XCTAssertEqual(messages.map { $0.message.values as? [Int32] }, [[3, 4], [3, 4]])
    let late = await outbox.messages(count: 3, timeout: .milliseconds(200))
    XCTAssertEqual(late.count, 2, "a vector change is sent once")

    try await send(OSCMessage("/Block/XY/position", values: [Float(1)]))
    let error = await outbox.messages(count: 3)
    XCTAssertEqual(error.last?.message.addressPattern.stringValue, "/error")
  }

  func testUnsubscribeWithoutPortCoversPortSubscriptions() async throws {
    try await send(OSCMessage("/subscribe", values: ["/Block/Gain/gain", Int32(9001)]))
    _ = await outbox.messages(count: 1)
    await outbox.removeAll()

    // as TouchOSC would on exit: no port, so every subscription from this host goes
    try await send(OSCMessage("/unsubscribe"))
    try await send(OSCMessage("/Block/Gain/gain", values: [Float(-20)]), from: otherClient)
    let messages = await outbox.messages(count: 1, timeout: .milliseconds(200))
    XCTAssertTrue(messages.isEmpty)
  }

  func testDestinationAddedBeforeRunningIsSentOnceRunning() async throws {
    let outbox = Outbox()
    let bridge = OSCOCABridge(address: client)
    let destination = try AnySocketAddress(
      family: sa_family_t(AF_INET),
      presentationAddress: "127.0.0.1:9300"
    )
    try await bridge.addDestination(destination, patterns: ["/Block/Gain/gain"])
    var messages = await outbox.messages(count: 1, timeout: .milliseconds(200))
    XCTAssertTrue(messages.isEmpty)

    // the bridge runs and its socket arrives
    await bridge.startOutbound()
    await bridge._startDraining(with: { data, destination in
      await outbox.append(data, to: destination)
    })
    messages = await outbox.messages(count: 1)
    XCTAssertEqual(messages.map(\.destination), ["127.0.0.1:9300"])
    XCTAssertEqual(messages.map(\.message.addressPattern.stringValue), ["/Block/Gain/gain"])
    await bridge.stop()
  }

  func testIPv6DestinationKeepsTheSourceAddress() async throws {
    let client6 = try AnySocketAddress(
      family: sa_family_t(AF_INET6),
      presentationAddress: "[::1]:9000"
    )
    try await send(
      OSCMessage("/subscribe", values: ["/Block/Gain/gain", Int32(9001)]),
      from: client6
    )
    let messages = await outbox.messages(count: 1)
    XCTAssertEqual(messages.map(\.destination), ["[::1]:9001"])
  }

  func testStaticDestinationSurvivesAPeerUnsubscribing() async throws {
    let destination = try AnySocketAddress(
      family: sa_family_t(AF_INET),
      presentationAddress: "127.0.0.1:9200"
    )
    try await send(OSCMessage("/Block/Mute/state", values: [false]))
    try await bridge.addDestination(destination, patterns: ["/Block/Mute/state"])
    _ = await outbox.messages(count: 1)
    await outbox.removeAll()

    // another client on the same host unsubscribing is not the app removing its destination
    try await send(OSCMessage("/unsubscribe"))
    try await send(OSCMessage("/unsubscribe", values: [Int32(9200)]))
    try await send(OSCMessage("/Block/Mute/state", values: [true]))
    let messages = await outbox.messages(count: 1)
    XCTAssertEqual(messages.map(\.destination), ["127.0.0.1:9200"])

    await bridge.removeDestination(destination)
    await outbox.removeAll()
    try await send(OSCMessage("/Block/Mute/state", values: [false]))
    let after = await outbox.messages(count: 1, timeout: .milliseconds(200))
    XCTAssertTrue(after.isEmpty)
  }

  func testWildcardMatchesEitherIDOfAVectorProperty() async throws {
    try await send(OSCMessage("/subscribe", values: ["/Block/*/5p2", Int32(9001)]))
    let messages = await outbox.messages(count: 1)
    XCTAssertEqual(messages.map(\.message.addressPattern.stringValue), ["/Block/XY/5p2"])
    try await send(OSCMessage("/unsubscribe", values: [Int32(9001)]))
  }

  func testDestinationAndItsOwnSubscriptionsAreSeparate() async throws {
    // the destination is also a client, which subscribes to the gain itself
    let destination = try AnySocketAddress(
      family: sa_family_t(AF_INET),
      presentationAddress: "127.0.0.1:9001"
    )
    try await send(OSCMessage("/Block/Mute/state", values: [false]))
    try await bridge.addDestination(destination, patterns: ["/Block/Mute/state"])
    try await send(OSCMessage("/subscribe", values: ["/Block/Gain/gain", Int32(9001)]))
    _ = await outbox.messages(count: 2)
    await outbox.removeAll()

    // its own goes with its /unsubscribe; the destination's does not
    try await send(OSCMessage("/unsubscribe", values: [Int32(9001)]))
    try await send(OSCMessage("/Block/Gain/gain", values: [Float(-41)]), from: otherClient)
    try await send(OSCMessage("/Block/Mute/state", values: [true]), from: otherClient)
    var messages = await outbox.messages(count: 2, timeout: .milliseconds(300))
    XCTAssertEqual(messages.map(\.message.addressPattern.stringValue), ["/Block/Mute/state"])
    await outbox.removeAll()

    // and the destination's goes with removeDestination, leaving what it subscribed to
    try await send(OSCMessage("/subscribe", values: ["/Block/Gain/gain", Int32(9001)]))
    _ = await outbox.messages(count: 1)
    await outbox.removeAll()
    await bridge.removeDestination(destination)
    try await send(OSCMessage("/Block/Mute/state", values: [false]), from: otherClient)
    try await send(OSCMessage("/Block/Gain/gain", values: [Float(-42)]), from: otherClient)
    messages = await outbox.messages(count: 2, timeout: .milliseconds(300))
    XCTAssertEqual(messages.map(\.message.addressPattern.stringValue), ["/Block/Gain/gain"])
    try await send(OSCMessage("/unsubscribe", values: [Int32(9001)]))
  }

  func testSocketIsClosedWithTheEventLoop() async throws {
    // the address is bound again once the first loop is cancelled
    let address = try AnySocketAddress(
      family: sa_family_t(AF_INET),
      presentationAddress: "127.0.0.1:18765"
    )
    let bridge = OSCOCABridge(address: address)
    await bridge.startOutbound()
    for _ in 0..<2 {
      // nil once cancelled by the test; the error if it ended by itself, as a bind failure
      let loop = Task { () -> (any Error)? in
        do {
          try await udpEventLoop(address: address, with: bridge)
        } catch {
          return Task.isCancelled ? nil : error
        }
        return nil
      }
      try await Task.sleep(for: .milliseconds(300))
      loop.cancel()
      if let error = await loop.value {
        XCTFail("the loop ended with \(error)")
      }
    }
    await bridge.stop()
  }

  #if os(Linux)
  /// What a peer at 127.0.0.1 is answered when it asks for the gain of a bridge bound to
  /// `interfaceName` on the wildcard address; nil if nothing comes back within a second.
  private func loopbackAnswer(interfaceName: String) async throws -> String? {
    let port = try unusedUDPPort()
    let address = try AnySocketAddress(
      family: sa_family_t(AF_INET),
      presentationAddress: "0.0.0.0:\(port)"
    )
    let bridge = OSCOCABridge(address: address, interfaceName: interfaceName)
    await bridge.startOutbound()
    let loop = Task {
      try await udpEventLoop(address: address, interfaceName: interfaceName, with: bridge)
    }
    defer { loop.cancel() }
    try await Task.sleep(for: .milliseconds(200))

    let fd = socket(AF_INET, Int32(SOCK_DGRAM.rawValue), 0)
    XCTAssertGreaterThanOrEqual(fd, 0)
    defer { close(fd) }
    var timeout = timeval(tv_sec: 1, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    let server = try AnySocketAddress(
      family: sa_family_t(AF_INET),
      presentationAddress: "127.0.0.1:\(port)"
    )
    let request = try OSCMessage("/Block/Gain/gain").rawData()
    let sent = request.withUnsafeBytes { bytes in
      server.withSockAddr { sendto(fd, bytes.baseAddress, bytes.count, 0, $0, $1) }
    }
    XCTAssertEqual(sent, request.count)
    var buffer = [UInt8](repeating: 0, count: 1500)
    let received = recv(fd, &buffer, buffer.count, 0)
    guard received > 0,
          case let .message(message) = try OSCPacket(from: Data(buffer.prefix(received)))
    else { return nil }
    return message.addressPattern.stringValue
  }

  func testBridgeBoundToLoopbackAnswersLoopbackPeers() async throws {
    let answer = try await loopbackAnswer(interfaceName: "lo")
    XCTAssertEqual(answer, "/Block/Gain/gain")
  }

  func testBridgeBoundToAnotherInterfaceIgnoresLoopbackPeers() async throws {
    guard let interfaces = if_nameindex() else { throw XCTSkip("no interfaces") }
    defer { if_freenameindex(interfaces) }
    var other: String?
    var index = 0
    while other == nil, interfaces[index].if_index != 0 {
      let name = String(cString: interfaces[index].if_name)
      if name != "lo" { other = name }
      index += 1
    }
    guard let other else { throw XCTSkip("no interface other than loopback") }
    let answer = try await loopbackAnswer(interfaceName: other)
    XCTAssertNil(answer)
  }

  func testEventLoopFailsWithoutTheInterface() async throws {
    let address = try AnySocketAddress(
      family: sa_family_t(AF_INET),
      presentationAddress: "0.0.0.0:\(unusedUDPPort())"
    )
    let refusals: [(String, Errno)] = [
      ("nosuchif0", Errno(rawValue: ENODEV)),
      ("", .invalidArgument),
      (String(repeating: "x", count: Int(IFNAMSIZ)), .invalidArgument),
    ]
    for (name, expected) in refusals {
      let bridge = OSCOCABridge(address: address, interfaceName: name)
      do {
        try await udpEventLoop(address: address, interfaceName: name, with: bridge)
        XCTFail("an event loop bound to \"\(name)\" ran")
      } catch {
        XCTAssertEqual(error as? Errno, expected, name)
      }
    }
  }

  /// A UDP port no one is bound to on 127.0.0.1, as the system chose it.
  private func unusedUDPPort() throws -> UInt16 {
    let fd = socket(AF_INET, Int32(SOCK_DGRAM.rawValue), 0)
    guard fd >= 0 else { throw Errno(rawValue: errno) }
    defer { close(fd) }
    var sin = sockaddr_in()
    sin.sin_family = sa_family_t(AF_INET)
    sin.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &sin) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
      }
    }
    guard bound else { throw Errno(rawValue: errno) }
    return UInt16(bigEndian: sin.sin_port)
  }
  #endif

  func testSubscribingToNothingIsAnError() async throws {
    try await send(OSCMessage("/subscribe", values: ["/Nope/*"]))
    let messages = await outbox.messages(count: 1)
    XCTAssertEqual(messages.map(\.message.addressPattern.stringValue), ["/error"])
    XCTAssertEqual(messages.first?.message.values.first as? String, "/subscribe")
  }

  func testErrorIsNotAnswered() async throws {
    try await send(OSCMessage("/error", values: ["/Block/Gain/volume", "badMethod"]))
    let messages = await outbox.messages(count: 1, timeout: .milliseconds(200))
    XCTAssertTrue(messages.isEmpty)
  }

  func testResubscribingAfterUnsubscribing() async throws {
    // the bridge's subscription to the object is made and removed each time
    for value in [Float(-30), Float(-31), Float(-32)] {
      try await send(OSCMessage("/subscribe", values: ["/Block/Gain/gain", Int32(9001)]))
      _ = await outbox.messages(count: 1)
      await outbox.removeAll()
      try await send(OSCMessage("/Block/Gain/gain", values: [value]), from: otherClient)
      let messages = await outbox.messages(count: 1)
      XCTAssertEqual(messages.map { $0.message.values as? [Float] }, [[value]])
      await outbox.removeAll()
      try await send(OSCMessage("/unsubscribe", values: [Int32(9001)]))
    }
  }

  func testStopKeepsStaticDestinations() async throws {
    let destination = try AnySocketAddress(
      family: sa_family_t(AF_INET),
      presentationAddress: "127.0.0.1:9400"
    )
    try await send(OSCMessage("/Block/Mute/state", values: [false]))
    try await bridge.addDestination(destination, patterns: ["/Block/Mute/state"])
    try await send(OSCMessage("/subscribe", values: ["/Block/Mute/state", Int32(9001)]))
    _ = await outbox.messages(count: 2)

    await bridge.stop()
    await outbox.removeAll()
    // a change while stopped is sent to no one
    try await send(OSCMessage("/Block/Mute/state", values: [true]))
    // as run() would: queue again, and drain with a new socket
    let outbox = outbox!
    await bridge.startOutbound()
    await bridge._startDraining(with: { data, destination in
      await outbox.append(data, to: destination)
    })

    // the destination was kept, and is sent the value it missed; the peer's subscription
    // went with the stop
    let messages = await outbox.messages(count: 1)
    let late = await outbox.messages(count: 2, timeout: .milliseconds(200))
    XCTAssertEqual(messages.map(\.destination), ["127.0.0.1:9400"])
    XCTAssertEqual(messages.map { $0.message.values as? [Bool] }, [[true]])
    XCTAssertEqual(late.count, 1)
    await bridge.removeDestination(destination)
  }

  func testQueuedValuesAreReplacedByNewerOnes() async throws {
    // no socket yet: what is sent waits in the queue
    let outbox = Outbox()
    let bridge = OSCOCABridge(address: client)
    await bridge.startOutbound()
    let peer = try AnySocketAddress(
      family: sa_family_t(AF_INET),
      presentationAddress: "127.0.0.1:9500"
    )
    try await bridge._handle(
      message: OSCMessage("/subscribe", values: ["/Block/Gain/gain", "/Block/Mute/state"])
        .rawData(),
      from: peer
    )
    // values no other test sets, as the device is shared and an unchanged value raises nothing
    for value in stride(from: Float(-60), through: -50, by: 1) {
      try await bridge._handle(
        message: OSCMessage("/Block/Gain/gain", values: [value]).rawData(),
        from: otherClient
      )
    }
    try await bridge._handle(message: OSCMessage("/nothing/here").rawData(), from: peer)
    try await bridge._handle(message: OSCMessage("/nothing/there").rawData(), from: peer)

    await bridge._startDraining(with: { data, destination in
      await outbox.append(data, to: destination)
    })
    let messages = await outbox.messages(count: 4)
    let late = await outbox.messages(count: 5, timeout: .milliseconds(200))
    // the gain's values became one, which went out with the latest value; the two errors,
    // queued after both initial values, were not merged
    XCTAssertEqual(late.count, 4)
    XCTAssertEqual(
      Set(messages.prefix(2).map(\.message.addressPattern.stringValue)),
      ["/Block/Gain/gain", "/Block/Mute/state"]
    )
    XCTAssertEqual(
      messages.suffix(2).map(\.message.addressPattern.stringValue),
      ["/error", "/error"]
    )
    let gain = messages.first { $0.message.addressPattern.stringValue == "/Block/Gain/gain" }
    XCTAssertEqual(gain?.message.values as? [Float], [-50])
    await bridge.stop()
  }

  func testStaticDestination() async throws {
    let destination = try AnySocketAddress(
      family: sa_family_t(AF_INET),
      presentationAddress: "127.0.0.1:9200"
    )
    // an unchanged value raises no event, so start from a known one
    try await send(OSCMessage("/Block/Mute/state", values: [false]))
    try await bridge.addDestination(destination, patterns: ["/Block/Mute/state"])
    var messages = await outbox.messages(count: 1)
    XCTAssertEqual(messages.map { $0.message.values as? [Bool] }, [[false]])
    await outbox.removeAll()

    try await send(OSCMessage("/Block/Mute/state", values: [true]))
    messages = await outbox.messages(count: 1)
    XCTAssertEqual(messages.map(\.destination), ["127.0.0.1:9200"])
    XCTAssertEqual(messages.map { $0.message.values as? [Bool] }, [[true]])
  }
}

private func XCTUnwrapAsync<T>(_ value: T?) throws -> T {
  try XCTUnwrap(value)
}
