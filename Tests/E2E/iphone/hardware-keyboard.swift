// Connects or disconnects a booted simulator's hardware keyboard: hardware-keyboard <device> on|off
// simctl has no option for it, so this asks CoreSimulator, as Simulator's Connect Hardware Keyboard does.
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 3, let udid = UUID(uuidString: arguments[1]), ["on", "off"].contains(arguments[2]) else {
    FileHandle.standardError.write(Data("Usage: hardware-keyboard <device> on|off\n".utf8))
    exit(2)
}
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}
let developer = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] ?? "/Applications/Xcode.app/Contents/Developer"
guard dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW) != nil,
      let contexts = NSClassFromString("SimServiceContext") as? NSObject.Type else { fail("CoreSimulator isn't available.") }

var error: NSError?
typealias Context = @convention(c) (AnyClass, Selector, NSString, UnsafeMutablePointer<NSError?>) -> NSObject?
let contextSelector = NSSelectorFromString("sharedServiceContextForDeveloperDir:error:")
let makeContext = unsafeBitCast(contexts.method(for: contextSelector), to: Context.self)
guard let context = makeContext(contexts, contextSelector, developer as NSString, &error) else {
    fail("CoreSimulator has no service context: \(error?.localizedDescription ?? "unknown error").")
}
typealias DeviceSet = @convention(c) (NSObject, Selector, UnsafeMutablePointer<NSError?>) -> NSObject?
let setSelector = NSSelectorFromString("defaultDeviceSetWithError:")
let makeSet = unsafeBitCast(context.method(for: setSelector), to: DeviceSet.self)
guard let devices = makeSet(context, setSelector, &error)?.value(forKey: "devicesByUDID") as? [UUID: NSObject],
      let device = devices[udid] else { fail("CoreSimulator has no device \(udid).") }

// CoreSimulator has hung here on a loaded hosted Mac. Giving up after 30 s leaves the caller time to try again.
DispatchQueue.global().asyncAfter(deadline: .now() + 30) { fail("CoreSimulator didn't answer within 30 s.") }
// Type 40 is the keyboard Simulator connects.
typealias Keyboard = @convention(c) (NSObject, Selector, Bool, UInt32, UnsafeMutablePointer<NSError?>) -> Bool
let keyboardSelector = NSSelectorFromString("setHardwareKeyboardEnabled:keyboardType:error:")
guard device.responds(to: keyboardSelector) else { fail("This CoreSimulator can't connect a hardware keyboard.") }
let connect = unsafeBitCast(device.method(for: keyboardSelector), to: Keyboard.self)
guard connect(device, keyboardSelector, arguments[2] == "on", 40, &error) else {
    fail("CoreSimulator didn't change the hardware keyboard: \(error?.localizedDescription ?? "unknown error").")
}
