import Foundation
@main struct Tests {
    static func main() throws {
        precondition(Decision.choose(source:"a",cloud:"a",oldSource:nil,oldCloud:nil) == .unchanged)
        precondition(Decision.choose(source:"b",cloud:"a",oldSource:"a",oldCloud:"a") == .push)
        precondition(Decision.choose(source:"a",cloud:"b",oldSource:"a",oldCloud:"a") == .pull)
        precondition(Decision.choose(source:"c",cloud:"b",oldSource:"a",oldCloud:"a") == .conflict)
        precondition(Decision.choose(source:"c",cloud:nil,oldSource:nil,oldCloud:nil) == .conflict)
        let id=UUID().uuidString
        let node:[String:Any]=["type":"vless","uuid":id,"tls":["enabled":true]]
        let input=try JSONSerialization.data(withJSONObject:["outbounds":[["type":"fallback"],node,node]],options:.sortedKeys)
        let key=Vault.generate()
        var box=try Vault.encrypt(input,key)
        let clear=try Vault.decrypt(box,key)
        precondition(clear==input && box.range(of:Data(id.utf8))==nil)
        let other=try Vault.encrypt(input,key)
        precondition(other != box)
        precondition((try? Vault.decrypt(box,Vault.generate()))==nil)
        box[box.count-1] ^= 1
        precondition((try? Vault.decrypt(box,key))==nil)
        precondition((try? Vault.decrypt(Data(),key))==nil)
        print("Round trip, ciphertext, random nonce, wrong key, tamper and truncation checks passed")
    }
}
