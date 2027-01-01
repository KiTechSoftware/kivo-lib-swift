import Foundation

public struct KivoItem {
    public let name: KivoName?
    public let value: KivoValue
}
public final class KivoValue {
    public let kind: String
    public let text: String
    public internal(set) var properties: [KivoName:KivoValue] = [:]
    public internal(set) var attributes: [KivoName:KivoValue] = [:]
    public internal(set) var items: [KivoItem] = []
    var namespaces: [String:String] = [:]
    init(_ kind:String,_ text:String="") { self.kind=kind;self.text=text }
    func with(_ attrs:[KivoName:KivoValue])->KivoValue {
        let v=KivoValue(kind,text);v.properties=properties;v.items=items;v.attributes=attrs;v.namespaces=namespaces;return v
    }
}
enum Values {
    static func number(_ raw:String) throws -> String {
        var s=raw.replacingOccurrences(of:"_",with:"").lowercased()
        if s.hasPrefix("+") { s.removeFirst() };let negative=s.hasPrefix("-");if negative { s.removeFirst() }
        var digits="",power=0
        if s.hasPrefix("0x") || s.hasPrefix("0o") || s.hasPrefix("0b") {
            let base=s.hasPrefix("0x") ? 16 : s.hasPrefix("0o") ? 8 : 2
            var d=[0]
            for c in s.dropFirst(2) {
                var carry=c.wholeNumberValue ?? Int(c.asciiValue ?? 97)-87
                for i in d.indices { let x=d[i]*base+carry;d[i]=x%10;carry=x/10 }
                while carry>0 { d.append(carry%10);carry/=10 }
            }
            digits=d.reversed().map(String.init).joined()
        } else {
            let e=s.components(separatedBy:"e"), m=e[0].components(separatedBy:".")
            digits=m.joined();power=(e.count>1 ? Int(e[1]) ?? 0 : 0)-(m.count>1 ? m[1].count : 0)
        }
        digits=String(digits.drop(while:{$0=="0"}));if digits.isEmpty { return "0" }
        let trimmed=String(digits.reversed().drop(while:{$0=="0"}).reversed());power+=digits.count-trimmed.count;digits=trimmed
        func count(_ p:Int)->Int { p>=0 ? digits.count+p : digits.count+p>0 ? digits.count : 1-p }
        func plain(_ p:Int)->String {
            if p>=0 { return digits+String(repeating:"0",count:p) }
            let n=digits.count+p
            if n>0 { return String(digits.prefix(n))+"."+String(digits.dropFirst(n)) }
            return "0."+String(repeating:"0",count: -n)+digits
        }
        let sign=negative ? "-" : ""
        if count(power)<=4096 { return sign+plain(power) }
        let ranges=[(-10000,-10000),(-9999,-1000),(-999,-100),(-99,-10),(-9,-1),(0,0),(1,9),(10,99),(100,999),(1000,9999),(10000,10000)]
        var best:(Int,Int,Int)?
        for (lo,hi) in ranges { for x in [power,power+digits.count-1,0] {
            let e=max(lo,min(hi,x)),cost=count(power-e)+String(abs(e)).count
            let candidate=(cost,abs(e),e)
            if cost<=4096 && (best==nil || candidate < best!) { best=candidate }
        } }
        if let b=best { return sign+plain(power-b.2)+"e"+String(b.2) }
        if power>=0 {
            var d=digits.compactMap{$0.wholeNumberValue}+Array(repeating:0,count:power),hex="",start=0
            let alphabet=Array("0123456789abcdef")
            while start<d.count {
                var rem=0
                for i in start..<d.count { let x=rem*10+d[i];d[i]=x/16;rem=x%16 }
                hex.append(alphabet[rem]);while start<d.count && d[start]==0 { start+=1 }
            }
            if hex.count<=4096 { return sign+"0x"+String(hex.reversed()) }
        }
        throw KivoError("RESOURCE","lex","number outside canonical profile")
    }
    static func quote(_ s:String)->String {
        var out="\""
        for c in s.unicodeScalars {
            switch c {
            case "\"":out+="\\\"";case "\\":out+="\\\\";case "\n":out+="\\n";case "\r":out+="\\r"
            case "\t":out+="\\t";case "\u{8}":out+="\\b";case "\u{c}":out+="\\f"
            default: if c.value<32 { out+=String(format:"\\u%04x",c.value) } else { out.unicodeScalars.append(c) }
            }
        };return out+"\""
    }
    static func namespaces(_ v:KivoValue)->[String:String] {
        var found=Set<String>()
        func walk(_ x:KivoValue) {
            for (n,a) in x.attributes { if !n.namespace.isEmpty { found.insert(n.namespace) };walk(a) }
            for (n,a) in x.properties { if !n.namespace.isEmpty { found.insert(n.namespace) };walk(a) }
            for a in x.items { if let n=a.name,!n.namespace.isEmpty { found.insert(n.namespace) };walk(a.value) }
        }
        walk(v);let sorted=found.sorted{$0.utf8.lexicographicallyPrecedes($1.utf8)}
        return Dictionary(uniqueKeysWithValues:sorted.enumerated().map{($0.element,"ns"+String($0.offset+1))})
    }
    static func canonical(_ root:KivoValue)->String {
        let ns=namespaces(root);var out=""
        for (uri,prefix) in ns.sorted(by:{$0.key.utf8.lexicographicallyPrecedes($1.key.utf8)}) {
            out+="namespace "+prefix+" = "+quote(uri)+"\n"
        }
        func indent(_ d:Int)->String { String(repeating:"    ",count:d) }
        func name(_ n:KivoName)->String {
            (n.namespace.isEmpty ? "" : ns[n.namespace]!+":")+(Syntax.name(n.local) ? n.local : quote(n.local))
        }
        func attrs(_ v:KivoValue,_ d:Int)->String {
            if v.attributes.isEmpty { return "" }
            let rows=v.attributes.sorted{$0.key<$1.key}.map { n,x in
                indent(d+1)+"@"+name(n)+(x.attributes.isEmpty ? "" : " "+attrs(x,d+1))+" = "+value(x,d+1,true)
            }
            return "(\n"+rows.joined(separator:",\n")+"\n"+indent(d)+")"
        }
        func named(_ n:KivoName,_ v:KivoValue,_ d:Int,_ top:Bool)->String {
            let a = name(n)+(v.attributes.isEmpty ? "" : " "+attrs(v,d))
            return a+(v.kind=="object" && !(top && n.namespace.isEmpty && n.local=="schema") ? " " : " = ")+value(v,d,true)
        }
        func value(_ v:KivoValue,_ d:Int,_ omit:Bool)->String {
            let prefix = !omit && !v.attributes.isEmpty ? attrs(v,d)+" " : ""
            var body:String
            if v.kind=="object" {
                let rows=v.properties.sorted{$0.key<$1.key}.map{indent(d+1)+named($0.key,$0.value,d+1,false)}
                body=rows.isEmpty ? "{}" : "{\n"+rows.joined(separator:",\n")+"\n"+indent(d)+"}"
            } else if v.kind=="array" {
                // Named and unnamed array entries retain their order.
                let values=v.items.map { item in indent(d+1)+(item.name.map{named($0,item.value,d+1,false)} ?? value(item.value,d+1,false)) }
                body=values.isEmpty ? "[]" : "[\n"+values.joined(separator:",\n")+"\n"+indent(d)+"]"
            } else { body=v.kind=="string" ? quote(v.text) : v.text }
            return prefix+body
        }
        if root.kind=="object" && root.attributes.isEmpty && !root.properties.isEmpty {
            for (n,v) in root.properties.sorted(by:{$0.key<$1.key}) { out+=named(n,v,0,true)+"\n" }
        } else { out+=value(root,0,false)+"\n" };return out
    }
    static func envelope(_ root:KivoValue)->[String:Any] {
        let ns=namespaces(root)
        var prefixes:[String:String]=[:];for (uri,p) in ns { prefixes[p]=uri }
        func name(_ n:KivoName)->[String:String] {
            var x=["local":n.local];if !n.namespace.isEmpty { x["namespace"]=ns[n.namespace] };return x
        }
        func entry(_ n:KivoName,_ v:KivoValue)->[String:Any] { ["@name":name(n),"@value":node(v)] }
        func node(_ v:KivoValue)->[String:Any] {
            var out:[String:Any]=["@type":v.kind]
            if v.kind=="object" { out["@value"]=v.properties.sorted{$0.key<$1.key}.map{entry($0.key,$0.value)} }
            else if v.kind=="array" { out["@value"]=v.items.map{ x -> [String:Any] in
                if let n=x.name { return entry(n,x.value) };return node(x.value)
            } }
            else if v.kind=="boolean" { out["@value"]=v.text=="true" }
            else if v.kind != "null" { out["@value"]=v.text }
            if !v.attributes.isEmpty { out["@attributes"]=v.attributes.sorted{$0.key<$1.key}.map{entry($0.key,$0.value)} }
            return out
        }
        return ["@namespaces":prefixes,"@value":node(root)]
    }
}
