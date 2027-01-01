import Foundation
import CoreFoundation

extension Validation {
    func json(_ root:KivoValue,_ schema:Any?) throws {
        guard let schema=schema else { throw bad() }
        func convert(_ v:KivoValue) throws -> Any {
            if !v.attributes.isEmpty { throw KivoError("REPRESENTATION","validate","attributes cannot be mapped") }
            switch v.kind {
            case "object":
                var d:[String:Any]=[:]
                for (k,x) in v.properties {
                    if !k.namespace.isEmpty { throw KivoError("REPRESENTATION","validate","namespaces cannot be mapped") }
                    d[k.local]=try convert(x)
                };return d
            case "array":
                return try v.items.map { x -> Any in
                    if x.name != nil { throw KivoError("REPRESENTATION","validate","named entries cannot be mapped") }
                    return try convert(x.value)
                }
            case "number":
                guard let n=Double(v.text),n.isFinite else { throw KivoError("REPRESENTATION","validate","number cannot be mapped") };return n
            case "boolean":return v.text=="true"
            case "null":return NSNull()
            default:return v.text
            }
        }
        let instance=try convert(root)
        func checkSchema(_ s:Any,_ depth:Int) throws {
            if depth>limits.nesting { throw KivoError("RESOURCE","schema","schema nesting exceeded") }
            if let b=s as? NSNumber,CFGetTypeID(b)==CFBooleanGetTypeID() { return }
            guard let d=s as? [String:Any] else { throw bad() }
            if let t=d["type"] {
                let ts=(t as? [String]) ?? (t as? String).map{[$0]} ?? []
                let allowed:Set<String>=["object","array","string","number","integer","boolean","null"]
                if ts.isEmpty || !ts.allSatisfy(allowed.contains) || Set(ts).count != ts.count { throw bad() }
            }
            for k in ["properties","patternProperties","dependentSchemas","$defs","definitions"] {
                if let v=d[k] {
                    guard let m=v as? [String:Any] else { throw bad() }
                    for x in m.values { try checkSchema(x,depth+1) }
                }
            }
            for k in ["allOf","anyOf","oneOf","prefixItems"] {
                if let v=d[k] {
                    guard let a=v as? [Any], !a.isEmpty else { throw bad() }
                    for x in a { try checkSchema(x,depth+1) }
                }
            }
            for k in ["items","contains","not","if","then","else","additionalProperties","unevaluatedProperties"] {
                if let x=d[k] { try checkSchema(x,depth+1) }
            }
        }
        try checkSchema(schema,0)
        func isBool(_ n:NSNumber)->Bool { CFGetTypeID(n)==CFBooleanGetTypeID() }
        func equal(_ a:Any,_ b:Any)->Bool {
            if let x=a as? NSNumber,let y=b as? NSNumber { return isBool(x)==isBool(y) && x.compare(y) == .orderedSame }
            if a is NSNull { return b is NSNull }
            if let x=a as? String,let y=b as? String { return x.utf8.elementsEqual(y.utf8) }
            if let x=a as? [Any],let y=b as? [Any] { return x.count==y.count && zip(x,y).allSatisfy{equal($0,$1)} }
            if let x=a as? [String:Any],let y=b as? [String:Any] { return x.count==y.count && x.allSatisfy{k,v in y[k].map{equal(v,$0)} ?? false} }
            return false
        }
        func type(_ t:String,_ v:Any)->Bool {
            switch t {
            case "object":return v is [String:Any]
            case "array":return v is [Any]
            case "string":return v is String
            case "null":return v is NSNull
            case "boolean":return (v as? NSNumber).map(isBool) ?? false
            case "number","integer":
                guard let n=v as? NSNumber,!isBool(n) else { return false }
                return t=="number" || n.doubleValue.rounded()==n.doubleValue
            default:return false
            }
        }
        func resolve(_ ref:String) throws -> Any {
            guard ref.hasPrefix("#") else { throw KivoError("AUTHORITY","schema","external JSON reference denied") }
            if ref=="#" { return schema }
            if ref.hasPrefix("#/") {
                var x:Any=schema
                for part in ref.dropFirst(2).components(separatedBy:"/") {
                    let key=part.replacingOccurrences(of:"~1",with:"/").replacingOccurrences(of:"~0",with:"~")
                    guard let y=(x as? [String:Any])?[key] else { throw bad() };x=y
                };return x
            }
            if let d=schema as? [String:Any],d["$anchor"] as? String==String(ref.dropFirst()) || d["$dynamicAnchor"] as? String==String(ref.dropFirst()) { return d }
            throw bad()
        }
        func walk(_ v:Any,_ s:Any,_ p:[[String:Any]],_ depth:Int,_ report:Bool) throws -> Bool {
            applications+=1
            if depth>limits.nesting || applications>limits.schemaApplications { throw KivoError("RESOURCE","validate","schema application budget exceeded") }
            let before=errors.count
            func fail(_ k:String) { if report { invalid(k,p) } else { errors.append([:]) } }
            func trial(_ x:Any,_ sub:Any,_ q:[[String:Any]]) throws -> Bool {
                let n=errors.count;let ok=try walk(x,sub,q,depth+1,false)
                errors.removeSubrange(n..<errors.count);return ok
            }
            if let b=s as? NSNumber,isBool(b) { if !b.boolValue { fail("false") };return errors.count==before }
            guard let d=s as? [String:Any] else { throw bad() }
            for k in ["$ref","$dynamicRef"] { if let ref=d[k] as? String {
                let sub=try resolve(ref)
                if report { _=try walk(v,sub,p,depth+1,true) }
                else { let ok=try trial(v,sub,p);if !ok { fail(k) } }
            } }
            if let t=d["type"] {
                let ts=(t as? [String]) ?? (t as? String).map{[$0]} ?? []
                if ts.isEmpty || !ts.contains(where:{type($0,v)}) { fail("type") }
            }
            if let c=d["const"],!equal(v,c) { fail("const") }
            if let en=d["enum"] as? [Any],!en.contains(where:{equal(v,$0)}) { fail("enum") }
            for k in ["allOf","anyOf","oneOf"] {
                if let list=d[k] as? [Any] {
                    let matches=try list.map{try trial(v,$0,p)}
                    if k=="allOf" {
                        for sub in list { _=try walk(v,sub,p,depth+1,report) }
                    } else if k=="anyOf" ? !matches.contains(true) : matches.filter({$0}).count != 1 { fail(k) }
                }
            }
            if let sub=d["not"],try trial(v,sub,p) { fail("not") }
            if let cond=d["if"] {
                let yes=try trial(v,cond,p)
                if let sub=d[yes ? "then":"else"] { _=try walk(v,sub,p,depth+1,report) }
            }
            if let n=v as? NSNumber,!isBool(n) {
                let a=n.doubleValue
                for k in ["minimum","maximum","exclusiveMinimum","exclusiveMaximum","multipleOf"] {
                    if let x=d[k] as? NSNumber {
                        let b=x.doubleValue
                        if k=="minimum" && a<b || k=="maximum" && a>b || k=="exclusiveMinimum" && a<=b || k=="exclusiveMaximum" && a>=b || k=="multipleOf" && (b<=0 || (a/b).rounded() != a/b) { fail(k) }
                    }
                }
            }
            if let str=v as? String {
                let n=str.unicodeScalars.count
                if let x=d["minLength"] as? Int,n<x { fail("minLength") }
                if let x=d["maxLength"] as? Int,n>x { fail("maxLength") }
                if let pat=d["pattern"] as? String {
                    let re=try pattern(pat.replacingOccurrences(of:"\\d",with:"[0-9]"))
                    if re.firstMatch(in:str,range:NSRange(str.startIndex...,in:str))==nil { fail("pattern") }
                }
            }
            if let obj=v as? [String:Any] {
                let props=d["properties"] as? [String:Any] ?? [:]
                func q(_ k:String)->[[String:Any]] { path(p,"property",KivoName(k)) }
                if let req=d["required"] as? [String] {
                    for k in req where obj[k]==nil { if report { invalid("required",q(k)) } else { fail("required") } }
                }
                for (k,x) in obj {
                    if let sub=props[k] { _=try walk(x,sub,q(k),depth+1,report) }
                    else if let sub=d["additionalProperties"] {
                        if let b=sub as? NSNumber,isBool(b),!b.boolValue { if report { invalid("additionalProperties",q(k)) } else { fail("additionalProperties") } }
                        else { _=try walk(x,sub,q(k),depth+1,report) }
                    }
                }
                if let n=d["minProperties"] as? Int,obj.count<n { fail("minProperties") }
                if let n=d["maxProperties"] as? Int,obj.count>n { fail("maxProperties") }
                if let deps=d["dependentRequired"] as? [String:[String]] {
                    for (k,ls) in deps where obj[k] != nil { for dep in ls where obj[dep]==nil { if report { invalid("dependentRequired",q(dep)) } else { fail("dependentRequired") } } }
                }
            }
            if let arr=v as? [Any] {
                if let n=d["minItems"] as? Int,arr.count<n { fail("minItems") }
                if let n=d["maxItems"] as? Int,arr.count>n { fail("maxItems") }
                if d["uniqueItems"] as? Bool==true {
                    var dup=false
                    for i in arr.indices { for j in 0..<i where equal(arr[i],arr[j]) { dup=true } }
                    if dup { fail("uniqueItems") }
                }
                let prefix=d["prefixItems"] as? [Any] ?? []
                for (i,x) in arr.enumerated() {
                    let q=path(p,"index",KivoName(""),i)
                    if i<prefix.count { _=try walk(x,prefix[i],q,depth+1,report) }
                    else if let sub=d["items"] { _=try walk(x,sub,q,depth+1,report) }
                }
                if let sub=d["contains"] {
                    let count=try arr.filter{try trial($0,sub,p)}.count
                    if count < (d["minContains"] as? Int ?? 1) || count > (d["maxContains"] as? Int ?? Int.max) { fail("contains") }
                }
            }
            return errors.count==before
        }
        _=try walk(instance,schema,[],0,true)
    }
}

