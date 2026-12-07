//
//  Script.swift
//  eqMac
//
//  Created by Roman Kisil on 01/11/2018.
//  Copyright © 2018 Roman Kisil. All rights reserved.
//

import Foundation
import STPrivilegedTask

class Script {
  static func sudo (_ name: String, started: (() -> Void)? = nil, _ finished: @escaping (Bool) -> Void) {
    guard let resourcePath = Bundle(for: self).resourcePath else {
      finished(false)
      return
    }
    let scriptAbsolutePath = resourcePath + "/" + name + ".sh"
    let task: STPrivilegedTask = STPrivilegedTask()
    task.launchPath = "/bin/sh"
    task.arguments = [scriptAbsolutePath]
    
    task.terminationHandler = { [weak task] _ in
      let status = task?.terminationStatus ?? -1
      task?.terminationHandler = nil
      finished(status == 0)
    }
    let err: OSStatus = task.launch()
    
    if (err != errAuthorizationSuccess) {
      task.terminationHandler = nil
      return finished(false)
    } else {
      started?()
    }
  }

  static func shell(_ command: String) -> String {
    let task = Process()
    let pipe = Pipe()

    task.standardOutput = pipe
    task.standardError = pipe
    task.arguments = ["-c", command]
    task.launchPath = "/bin/sh"
    do {
      try task.run()
    } catch {
      Console.log("Failed to run shell command: \(error)")
      return ""
    }

    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    let output = String(data: data, encoding: .utf8) ?? ""

    return output
  }
  
  static func apple (_ name: String) {
    guard let resourcePath = Bundle(for: self).resourcePath else {
      Console.log("Missing bundle resourcePath for AppleScript '\(name)'")
      return
    }
    let scriptAbsolutePath = resourcePath + "/" + name + ".scpt"
    var loadError: NSDictionary?
    guard let script = NSAppleScript(contentsOf: URL(fileURLWithPath: scriptAbsolutePath), error: &loadError) else {
      Console.log("Failed to load AppleScript '\(name)': \(String(describing: loadError))")
      return
    }
    var execError: NSDictionary?
    script.executeAndReturnError(&execError)
    if let execError = execError {
      Console.log("Failed to execute AppleScript '\(name)': \(execError)")
    }
  }
}
