import Foundation
@main struct Check {
 static func main() {
  for (line,expectReconnect,expectReady) in [("GET /ready HTTP/1.1",false,true),("POST /reconnect HTTP/1.0",true,false),("GET /ready?source=shortcut HTTP/1.1",false,true),("GET /ready-extra HTTP/1.1",false,false),("POST /reconnectivity HTTP/1.1",false,false),("GET /ready/path HTTP/1.1",false,false),("HEAD /ready HTTP/1.1",false,false)] {
   let (a,b)=routeFlags(line);precondition(a==expectReconnect && b==expectReady,"Wrong route for \(line)")
  }
  let request=Data("GET /ready HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8)
  for split in 1..<request.count {
   let connection=NWConnection([Data(request.prefix(split)),Data(request.dropFirst(split))])
   var result:String?
   readRequest(from:connection) {result=$0}
   precondition(result=="GET /ready HTTP/1.1","Fragmented request was not assembled at byte \(split)")
  }
  var line:String?
  readRequest(from:NWConnection(request.map{Data([$0])})) {line=$0}
  precondition(line=="GET /ready HTTP/1.1")
  readRequest(from:NWConnection([Data(repeating:65,count:4096)])) {line=$0}
  precondition(line=="","Unbounded request was accepted")
  readRequest(from:NWConnection([Data("GET /ready".utf8)])) {line=$0}
  precondition(line=="","Disconnected incomplete request was accepted")
  let broken=NWConnection([Data("GET /".utf8),Data("ready HTTP/1.1\r\n".utf8)])
  broken.failure=NSError(domain:"fixture",code:1)
  readRequest(from:broken) {line=$0}
  precondition(line=="","Receive error was ignored")
  print("PASS: history-reconnect-route")
 }
}
