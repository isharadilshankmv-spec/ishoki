import Foundation
final class NWConnection {
 private var chunks:[Data]
 var failure: Error?
 init(_ chunks:[Data]) {self.chunks=chunks}
 func receive(minimumIncompleteLength:Int,maximumLength:Int,completion:@escaping(Data?,Int?,Bool,Error?)->Void) {
  let data=chunks.isEmpty ? nil : chunks.removeFirst()
  completion(data,nil,chunks.isEmpty,failure)
 }
}
