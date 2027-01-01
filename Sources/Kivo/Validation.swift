import Foundation
import CoreFoundation

final class Validation {
    let limits:Limits
    var errors:[[String:Any]]=[], applications=0, work=0
    init(_ limits:Limits) { self.limits=limits }
    func bad()->KivoError { KivoError("SCHEMA","schema","invalid schema") }
    func field(_ v:KivoValue,_ k:String)->KivoValue? { v.properties[KivoName(k)] }
    func integer(_ v:KivoValue)->Bool {
        if v.kind != "number" { return false }
        let s=v.text.lowercased();if s.hasPrefix("0x") || s.hasPrefix("-0x") { return true }
        let parts=s.components(separatedBy:"e"),m=parts[0].components(separatedBy:".")
        let exp=parts.count>1 ? Int(parts[1]) ?? 0 : 0
        return exp >= (m.count>1 ? m[1].count : 0)
    }
    func matches(_ t:String,_ v:KivoValue)->Bool {
        if t=="integer" { return integer(v) };if t=="decimal" { return v.kind=="number" && !integer(v) };return t==v.kind
    }
    func dependency(_ s:String,_ schema:KivoValue) throws -> KivoName {
        let p=s.split(separator:":",maxSplits:1,omittingEmptySubsequences:false).map(String.init)
        if p.count==1 { return KivoName(s) }
        guard let uri=schema.namespaces[p[0]] else { throw bad() };return KivoName(p[1],uri)
    }
    func pattern(_ p:String) throws -> NSRegularExpression {
        if p.unicodeScalars.count>limits.patternLength { throw KivoError("RESOURCE","schema","pattern length exceeded") }
        let chars=Array(p.unicodeScalars);var escaped=false,inClass=false,previous=false,branch=false,i=0
        while i<chars.count {
            let c=chars[i];i+=1
            if escaped {
                if !"\\.[](){}?*+|^$-".unicodeScalars.contains(c) { throw bad() }
                escaped=false;previous=true;branch=true;continue
            }
            if c=="\\" { escaped=true;continue }
            if inClass { if c=="]" { inClass=false };continue }
            if c=="[" { inClass=true;previous=true;branch=true;continue }
            if c=="(" { if i<chars.count && chars[i]=="?" { throw bad() };previous=false;continue }
            if c=="|" { if !branch || i==chars.count || chars[i]==")" || chars[i]=="|" { throw bad() };branch=false;previous=false;continue }
            if c=="^" || c=="$" {
                if i<chars.count && "?*+{".unicodeScalars.contains(chars[i]) { throw bad() };previous=false;branch=true;continue
            }
            if "?*+{".unicodeScalars.contains(c) {
                if !previous { throw bad() }
                if c=="{" {
                    var j=i;while j<chars.count && chars[j] != "}" { j+=1 }
                    if j==chars.count { throw bad() }
                    let raw=String(String.UnicodeScalarView(chars[i..<j])),parts=raw.components(separatedBy:",")
                    guard parts.count<=2,let lo=Int(parts[0]),lo>=0 else { throw bad() }
                    if lo>limits.patternRepetition { throw KivoError("RESOURCE","schema","pattern repetition exceeded") }
                    if parts.count==2 && !parts[1].isEmpty {
                        guard let hi=Int(parts[1]),hi>=lo else { throw bad() }
                        if hi>limits.patternRepetition { throw KivoError("RESOURCE","schema","pattern repetition exceeded") }
                    };i=j+1
                };previous=false;continue
            }
            if c==")" { previous=true;branch=true;continue };previous=true;branch=true
        }
        if escaped || inClass { throw bad() }
        do { return try NSRegularExpression(pattern:p.isEmpty ? "(?:)" : p) } catch { throw bad() }
    }
    func check(_ s:KivoValue,_ child:Bool=false,_ depth:Int=0) throws {
        if depth>limits.nesting { throw KivoError("RESOURCE","schema","schema nesting exceeded") }
        if s.kind != "object" { throw bad() }
        let types:Set<String>=["object","array","string","number","integer","decimal","boolean","null"]
        let keys:Set<String>=["type","attributes","additionalAttributes","required","enum","default","properties","additionalProperties",
          "dependentRequired","minimum","maximum","exclusiveMinimum","exclusiveMaximum","minLength","maxLength","pattern",
          "minItems","maxItems","uniqueItems","items","elementNames","additionalElementNames"]
        var ts=Set<String>()
        if let t=field(s,"type") {
            let list=t.kind=="array" ? t.items.map{$0.value} : [t]
            if list.isEmpty { throw bad() }
            for x in list { if x.kind != "string" || !types.contains(x.text) || !ts.insert(x.text).inserted { throw bad() } }
        }
        func group(_ a:[String])->Bool { ts.isEmpty || a.contains(where:ts.contains) }
        for (n,v) in s.properties {
            let k=n.local
            if !n.namespace.isEmpty || !keys.contains(k) { throw bad() }
            if ["minimum","maximum","exclusiveMinimum","exclusiveMaximum"].contains(k) && (!group(["number","integer","decimal"]) || v.kind != "number") { throw bad() }
            if ["minLength","maxLength","minItems","maxItems"].contains(k) && (!integer(v) || (Double(v.text) ?? -1)<0) { throw bad() }
            if ["minLength","maxLength","pattern"].contains(k) && !group(["string"]) { throw bad() }
            if ["minItems","maxItems","uniqueItems","items","elementNames","additionalElementNames"].contains(k) && !group(["array"]) { throw bad() }
            if ["properties","additionalProperties","dependentRequired"].contains(k) && !group(["object"]) { throw bad() }
            if ["required","additionalProperties","additionalAttributes","additionalElementNames","uniqueItems"].contains(k) && v.kind != "boolean" { throw bad() }
            if k=="required" && !child { throw bad() }
            if k=="pattern" { if v.kind != "string" { throw bad() };_=try pattern(v.text) }
            if ["properties","attributes","elementNames"].contains(k) {
                if v.kind != "object" { throw bad() };for x in v.properties.values { try check(x,k != "elementNames",depth+1) }
            }
            if k=="items" { try check(v,false,depth+1) }
            if k=="enum" {
                if v.kind != "array" || v.items.isEmpty { throw bad() };var seen=Set<String>()
                for x in v.items { if x.name != nil || !seen.insert(Values.canonical(x.value)).inserted { throw bad() } }
            }
            if k=="dependentRequired" {
                if v.kind != "object" { throw bad() }
                for x in v.properties.values {
                    if x.kind != "array" { throw bad() };var seen=Set<KivoName>()
                    for a in x.items {
                        if a.name != nil || a.value.kind != "string" { throw bad() }
                        if !seen.insert(try dependency(a.value.text,s)).inserted { throw bad() }
                    }
                }
            }
        }
        for (lo,hi) in [("minLength","maxLength"),("minItems","maxItems"),("minimum","maximum"),
                         ("exclusiveMinimum","maximum"),("minimum","exclusiveMaximum"),("exclusiveMinimum","exclusiveMaximum")] {
            if let a=field(s,lo),let b=field(s,hi),let x=Double(a.text),let y=Double(b.text),
               x>y || x==y && (lo.hasPrefix("exclusive") || hi.hasPrefix("exclusive")) { throw bad() }
        }
        if let d=field(s,"default"),!ts.isEmpty,!ts.contains(where:{matches($0,d)}) { throw bad() }
    }
    func path(_ p:[[String:Any]],_ kind:String,_ n:KivoName=KivoName(""),_ i:Int=0)->[[String:Any]] {
        if kind=="index" { return p+[["kind":kind,"index":i]] }
        var name=["local":n.local];if !n.namespace.isEmpty { name["namespace"]=n.namespace }
        return p+[["kind":kind,"name":name]]
    }
    func invalid(_ k:String,_ p:[[String:Any]]) {
        errors.append(["code":"KIVO_VALIDATION","phase":"validate","path":p,"message":"constraint failed: "+k,"constraint":k])
    }
    func walk(_ v:KivoValue,_ s:KivoValue,_ p:[[String:Any]],_ depth:Int) throws {
        applications+=1
        if depth>limits.nesting || applications>limits.schemaApplications { throw KivoError("RESOURCE","validate","schema application budget exceeded") }
        if let t=field(s,"type") {
            let types=t.kind=="array" ? t.items.map{$0.value.text} : [t.text]
            if !types.contains(where:{matches($0,v)}) { invalid("type",p) }
        }
        if let en=field(s,"enum"),!en.items.contains(where:{Values.canonical($0.value)==Values.canonical(v)}) { invalid("enum",p) }
        if v.kind=="number",let a=Double(v.text) {
            for k in ["minimum","maximum","exclusiveMinimum","exclusiveMaximum"] {
                if let x=field(s,k),let b=Double(x.text),
                   k=="minimum" && a<b || k=="maximum" && a>b || k=="exclusiveMinimum" && a<=b || k=="exclusiveMaximum" && a>=b { invalid(k,p) }
            }
        }
        if v.kind=="string" || v.kind=="array" {
            let arr=v.kind=="array",n=arr ? v.items.count : v.text.unicodeScalars.count
            let lo=arr ? "minItems":"minLength",hi=arr ? "maxItems":"maxLength"
            if let x=field(s,lo),Double(n)<(Double(x.text) ?? 0) { invalid(lo,p) }
            if let x=field(s,hi),Double(n)>(Double(x.text) ?? 0) { invalid(hi,p) }
        }
        if let pat=field(s,"pattern"),v.kind=="string" {
            work+=(pat.text.unicodeScalars.count+1)*(v.text.unicodeScalars.count+1)
            if work>limits.patternWork { throw KivoError("RESOURCE","schema","pattern work exceeded") }
            let regex=try pattern(pat.text)
            if regex.firstMatch(in:v.text,range:NSRange(v.text.startIndex...,in:v.text))==nil { invalid("pattern",p) }
        }
        func members(_ key:String,_ extra:String,_ kind:String,_ actual:[KivoName:KivoValue]) throws {
            let map=field(s,key)
            if let m=map { for (n,sub) in m.properties {
                let q=path(p,kind,n)
                if let x=actual[n] { try walk(x,sub,q,depth+1) }
                else if field(sub,"required")?.text=="true" { invalid("required",q) }
            } }
            if let allow=field(s,extra),allow.text=="false" {
                for n in actual.keys where map?.properties[n]==nil { invalid(extra,path(p,kind,n)) }
            }
        }
        if v.kind=="object" { try members("properties","additionalProperties","property",v.properties) }
        try members("attributes","additionalAttributes","attribute",v.attributes)
        if v.kind=="object",let deps=field(s,"dependentRequired") {
            for (n,a) in deps.properties where v.properties[n] != nil {
                for x in a.items { let key=try dependency(x.value.text,s);if v.properties[key]==nil { invalid("dependentRequired",path(p,"property",key)) } }
            }
        }
        if v.kind=="array" {
            if field(s,"uniqueItems")?.text=="true" {
                var seen=Set<String>()
                for item in v.items {
                    let key=(item.name.map{$0.namespace+"\u{0}"+$0.local} ?? "\u{1}")+"\u{0}"+Values.canonical(item.value)
                    if !seen.insert(key).inserted { invalid("uniqueItems",p);break }
                }
            }
            for (i,x) in v.items.enumerated() {
                let q=path(p,"index",KivoName(""),i)
                if let sub=field(s,"items") { try walk(x.value,sub,q,depth+1) }
                if let n=x.name {
                    if let sub=field(s,"elementNames")?.properties[n] { try walk(x.value,sub,q,depth+1) }
                    else if field(s,"additionalElementNames")?.text=="false" { invalid("additionalElementNames",q) }
                }
            }
        }
    }
    func native(_ v:KivoValue,_ s:KivoValue) throws { try check(s);try walk(v,s,[],0) }
    func sorted() {
        func key(_ d:[String:Any])->String {
            let p=d["path"] as? [[String:Any]] ?? []
            return p.map { x in
                let n=x["name"] as? [String:String] ?? [:]
                return (x["kind"] as? String ?? "")+":"+(n["namespace"] ?? "")+":"+(n["local"] ?? "")+":"+String(format:"%020d",x["index"] as? Int ?? 0)
            }.joined(separator:"/")+":"+(d["constraint"] as? String ?? "")
        }
        errors.sort{key($0).utf8.lexicographicallyPrecedes(key($1).utf8)}
    }
}

