//
//  File.swift
//  eqMac
//
//  Created by Roman Kisil on 09/05/2018.
//  Copyright © 2018 Roman Kisil. All rights reserved.
//
import Foundation
import WebKit
import WebViewJavascriptBridge
import SwiftyJSON

struct BridgeResponseData: Codable {
  let error: String?
  let data: JSON?
}

struct BridgeResponse {
  let send: (_ data: JSON?) -> Void
  let error: (_ err: String) -> Void
}

class Bridge {
  var bridge: WebViewJavascriptBridge!
  init(webView: WKWebView) {
    self.bridge = WebViewJavascriptBridge(forWebView: webView)
  }

  func call (handler: String, data: JSON?, _ callback: ((String?, JSON?) -> Void)? = nil) {
    self.bridge.callHandler(handler, data: data?.dictionaryObject ?? data?.object, responseCallback: { respData in
      guard let callback = callback else { return }
      if let dict = respData as? [String: Any] {
        if let error = dict["error"] as? String {
          callback(error, nil)
          return
        }
        let payload = dict["data"].map { JSON($0) }
        callback(nil, payload)
        return
      }
      if let data = respData as? BridgeResponseData {
        if let error = data.error {
          callback(error, nil)
          return
        }
        callback(nil, data.data)
        return
      }
      callback("Invalid Response Data: \(String(describing: respData))", nil)
    })
  }

  func on (event: String, handler: @escaping (_ data: JSON?, _ res: BridgeResponse) -> Void) {
    self.bridge.registerHandler(event) { (data, responseCallback) in
      let send: (JSON?) -> Void = { resp in
        guard let resp = resp, resp != JSON.null, resp.type != SwiftyJSON.Type.unknown else {
          responseCallback?([ "data": nil ])
          return
        }
        if let dict = resp.dictionaryObject {
          responseCallback?([ "data": dict ])
        } else if let array = resp.arrayObject {
          responseCallback?([ "data": array ])
        } else if let str = resp.string {
          responseCallback?([ "data": str ])
        } else if let bool = resp.bool {
          responseCallback?([ "data": bool ])
        } else if let num = resp.number {
          responseCallback?([ "data": num ])
        } else {
          responseCallback?([ "data": resp.object ])
        }
      }
      let error: (String) -> Void = { err in
        responseCallback?([ "error": err ])
      }
      handler(data.map { JSON($0) }, BridgeResponse(send: send, error: error))
    }
  }
}
