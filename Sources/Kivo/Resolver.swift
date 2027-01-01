import Foundation

public struct KivoDocument {
    public let root: KivoValue
    let schemas: [(KivoValue?,String?)]
}
final class Binding {
    let expr:Expr
    unowned let scope:Scope
    var state=0, value:KivoValue?
    init(_ expr:Expr,_ scope:Scope) { self.expr=expr;self.scope=scope }
}
final class Scope {
    let parent:Scope?, identity:String, depth:Int
    var definitions:[String:Binding]=[:], namespaces:[String:String]=[:], aliases:[String:[String:Binding]]=[:]
    init(_ parent:Scope?,_ identity:String,_ depth:Int) { self.parent=parent;self.identity=identity;self.depth=depth }
    func find<T>(_ name:String,_ select:(Scope)->[String:T])->T? {
        var s:Scope?=self;while let x=s { if let v=select(x)[name] { return v };s=x.parent };return nil
    }
    func expand(_ name:KivoName) throws -> KivoName {
        if name.namespace.isEmpty { return KivoName(name.local) }
        guard let uri=find(name.namespace,{$0.namespaces}) else { throw KivoError("NAMESPACE","resolve","unknown namespace") }
        return KivoName(name.local,uri)
    }
}
final class Resolver {
    let limits:Limits, request:[String:Any]
    var visits=0, bytes=0, tokens=0, imports=0, expanded=0, depth=0, evalDepth=0
    var active:Set<String>=["<input>"], cache:[String:([String:Binding],Int)]=[:], heights:[String:Int]=[:]
    var schemas:[(KivoValue?,String?)]=[]
    var scopes:[Scope]=[]
    init(_ limits:Limits,_ request:[String:Any]) { self.limits=limits;self.request=request }
    func error(_ code:String,_ message:String)->KivoError { KivoError(code,"resolve",message) }
    func charge(_ n:Int=1) throws {
        if n>limits.visits-visits { throw error("RESOURCE","visit budget exceeded") };visits+=n
    }
    func parse(_ source:String) throws -> [Stmt] {
        let ts=try Syntax.scan(source,limits), size=source.utf8.count
        let count=ts.filter{ !["nl","comment","end"].contains($0.kind) }.count
        if size>limits.aggregateBytes-bytes || count>limits.aggregateTokens-tokens { throw error("RESOURCE","aggregate budget exceeded") }
        bytes+=size;tokens+=count;return try Parser(ts,limits).statements()
    }
    func imported(_ s:Scope,_ raw:String) throws -> [String:Binding] {
        if raw.isEmpty { throw error("AUTHORITY","empty import path") }
        let path=raw.hasSuffix(".kivo") ? raw : raw+".kivo"
        let authority=request["authority"] as? [String:Any] ?? [:]
        guard (authority["imports"] as? [String] ?? []).contains(path) else { throw error("AUTHORITY","resource access denied") }
        if active.contains(path) { throw error("CYCLE","circular import") }
        if let (result,height)=cache[path] {
            if s.depth+1+height>limits.importDepth { throw error("RESOURCE","import depth exceeded") }
            heights[s.identity]=max(heights[s.identity,default:0],1+height);return result
        }
        imports+=1;if imports>limits.importedDocuments || s.depth+1>limits.importDepth { throw error("RESOURCE","import limit exceeded") }
        let rs=request["resources"] as? [[String:Any]] ?? []
        guard let content=rs.first(where:{($0["kind"] as? String)=="import" && ($0["identity"] as? String)==path})?["content"] as? String else {
            throw error("IMPORT","resource unavailable")
        }
        active.insert(path);defer { active.remove(path) }
        let n=schemas.count, st=try parse(content), child=Scope(nil,path,s.depth+1)
        scopes.append(child)
        try collect(st,child);_=try members(st,child,false)
        let result=exports(st,child);schemas.removeSubrange(n..<schemas.count)
        let height=heights[path,default:0];heights[s.identity]=max(heights[s.identity,default:0],1+height)
        cache[path]=(result,height);return result
    }
    func exports(_ st:[Stmt],_ s:Scope)->[String:Binding] {
        var out:[String:Binding]=[:]
        for t in st where t.exported {
            if t.kind=="define" { out[t.name.local]=s.definitions[t.name.local] }
            if t.kind=="import" { for n in t.names { out[n]=s.definitions[n] } }
        };return out
    }
    func collect(_ st:[Stmt],_ s:Scope) throws {
        for t in st {
            if t.kind=="define" {
                if s.definitions[t.name.local] != nil { throw error("DUPLICATE","duplicate definition") }
                s.definitions[t.name.local]=Binding(t.value!,s)
            }
            if t.kind=="namespace" {
                if s.namespaces[t.name.local] != nil { throw error("DUPLICATE","duplicate namespace") }
                guard let u=URL(string:t.path),u.scheme != nil,t.path.utf8.allSatisfy({$0<128}),
                      t.path.range(of:#"%(?![0-9a-fA-F]{2})"#,options:.regularExpression)==nil else {
                    throw error("NAMESPACE","namespace must be absolute URI")
                }
                s.namespaces[t.name.local]=t.path
            }
        }
        for t in st where t.kind=="import" {
            let pub=try imported(s,t.path)
            if !t.alias.isEmpty {
                if s.aliases[t.alias] != nil { throw error("DUPLICATE","duplicate alias") };s.aliases[t.alias]=pub
            }
            for n in t.names {
                guard let b=pub[n] else { throw error("IMPORT","definition is not public") }
                if s.definitions[n] != nil { throw error("DUPLICATE","import collision") };s.definitions[n]=b
            }
        }
    }
    func bind(_ b:Binding?) throws -> KivoValue {
        guard let b=b else { throw error("REFERENCE","missing definition") }
        if b.state==1 { throw error("CYCLE","circular reference") }
        if b.state==0 { b.state=1;b.value=try eval(b.expr,b.scope);b.state=2 };return b.value!
    }
    func copy(_ v:KivoValue,_ d:Int=0) throws {
        if d>limits.nesting { throw error("RESOURCE","value nesting exceeded") };try charge()
        for x in v.attributes.values { try copy(x,d+1) };for x in v.properties.values { try copy(x,d+1) }
        for x in v.items { try copy(x.value,d+1) }
    }
    func copyCharge(_ v:KivoValue) throws {
        try copy(v);let n=Values.canonical(v).utf8.count
        if n>limits.expansionBytes-expanded { throw error("RESOURCE","expansion budget exceeded") };expanded+=n
    }
    func reference(_ r:Ref,_ s:Scope,_ spread:Bool) throws -> KivoValue {
        let b:Binding?
        if r.alias.isEmpty { b=s.find(r.name,{$0.definitions}) }
        else { b=s.find(r.alias,{$0.aliases})?[r.name] }
        var v=try bind(b)
        for step in r.steps {
            if step.kind=="index" {
                guard v.kind=="array" && step.index<v.items.count else { throw error("REFERENCE","invalid index") }
                v=v.items[step.index].value
            } else {
                let key=try s.expand(step.name), x=step.kind=="attribute" ? v.attributes[key] : v.properties[key]
                guard let x=x else { throw error("REFERENCE","missing selector") };v=x
            }
        }
        if !spread { try copyCharge(v) }
        else if v.kind=="object" { for x in v.properties.values { try copyCharge(x) } }
        else if v.kind=="array" { for x in v.items { try copyCharge(x.value) } }
        return v
    }
    func put(_ map:inout [KivoName:KivoValue],_ n:KivoName,_ v:KivoValue,_ replace:Bool=false) throws {
        let exists=map[n] != nil
        if exists && !replace { throw error("DUPLICATE","duplicate name") }
        if !exists && replace { throw error("REFERENCE","override target missing") };map[n]=v
    }
    func eval(_ n:Expr,_ s:Scope) throws -> KivoValue {
        evalDepth+=1;defer { evalDepth-=1 }
        if evalDepth>256 { throw error("RESOURCE","evaluation depth exceeded") };try charge()
        var v:KivoValue
        switch n.kind {
        case "scalar":
            let t=n.token
            if t.kind=="str" || t.kind=="multi" { v=KivoValue("string",t.text) }
            else if t.kind=="num" { v=KivoValue("number",try Values.number(t.text)) }
            else { v=KivoValue(t.text=="null" ? "null":"boolean",t.text) }
        case "ref": v=try reference(n.ref,s,false)
        case "object":
            let child=Scope(s,s.identity,s.depth);scopes.append(child);try collect(n.statements,child);v=try members(n.statements,child,false)
        case "array":
            v=KivoValue("array")
            for (name,e) in n.items {
                if e.kind=="spread" {
                    let x=try reference(e.ref,s,true)
                    if x.kind != "array" { throw error("REFERENCE","spread requires array") };v.items+=x.items
                } else {
                    let key=try name.map { try s.expand($0) }
                    v.items.append(KivoItem(name:key,value:try eval(e,s)))
                }
            }
        default: throw error("REFERENCE","invalid expression")
        }
        if !n.attrs.isEmpty {
            var a=v.attributes
            for (name,e) in n.attrs { try put(&a,try s.expand(name),try eval(e,s)) };v=v.with(a)
        };return v
    }
    func members(_ st:[Stmt],_ s:Scope,_ root:Bool) throws -> KivoValue {
        let v=KivoValue("object")
        for t in st {
            switch t.kind {
            case "define": _=try bind(s.definitions[t.name.local])
            case "root": return try eval(t.value!,s)
            case "schema": if root { schemas.append((try t.value.map{try eval($0,s)},t.value==nil ? t.path : nil)) }
            case "property","attribute","override":
                let n=try s.expand(t.name),x=try eval(t.value!,s)
                if t.kind=="attribute" { try put(&v.attributes,n,x) }
                else { try put(&v.properties,n,x,t.kind=="override") }
            case "spread":
                let x=try reference(t.ref,s,true)
                if x.kind != "object" { throw error("REFERENCE","spread requires object") }
                for (n,a) in x.properties { try put(&v.properties,n,a) }
            default: break
            }
        }
        var cur:Scope?=s
        while let c=cur { for (k,u) in c.namespaces where v.namespaces[k]==nil { v.namespaces[k]=u };cur=c.parent }
        return v
    }
    func read(_ source:String) throws -> KivoDocument {
        if let version=request["specVersion"] as? String,version != "1.0" { throw error("VERSION","unsupported specification version") }
        let st=try parse(source),s=Scope(nil,"<input>",0);scopes.append(s);try collect(st,s);let root=try members(st,s,true)
        if Values.canonical(root).utf8.count>limits.expansionBytes-expanded { throw error("RESOURCE","expansion budget exceeded") }
        return KivoDocument(root:root,schemas:schemas)
    }
}
