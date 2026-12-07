

import Foundation
import CoreAudio.AudioServerPlugIn

extension AudioObjectPropertySelector {
  public static func fromString (_ str: String) -> AudioObjectPropertySelector {
    return AudioObjectPropertySelector(UInt32.init(from: str.byteArray))
  }
  
  public var code: String {
    let bytes = withUnsafeBytes(of: self.bigEndian, Array.init)
    if let str = String(bytes: bytes, encoding: .utf8) {
      return str
    }
    return String(format: "0x%08X", self)
  }
}

