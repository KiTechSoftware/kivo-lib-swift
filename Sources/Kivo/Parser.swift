import Foundation

public struct KivoName: Hashable, Comparable {
    public var namespace: String, local: String
    public init(_ local: String, _ namespace: String = "") { self.local=local; self.namespace=namespace }
    public static func == (a: Self, b: Self) -> Bool {
        a.namespace.utf8.elementsEqual(b.namespace.utf8) && a.local.utf8.elementsEqual(b.local.utf8)
    }
    public func hash(into h: inout Hasher) {
        h.combine(namespace.utf8.count);for x in namespace.utf8 { h.combine(x) }
        h.combine(local.utf8.count);for x in local.utf8 { h.combine(x) }
    }
    public static func < (a: Self,b: Self) -> Bool {
        if !a.namespace.utf8.elementsEqual(b.namespace.utf8) { return a.namespace.utf8.lexicographicallyPrecedes(b.namespace.utf8) }
        return a.local.utf8.lexicographicallyPrecedes(b.local.utf8)
    }
}
struct Step { var kind: String; var name=KivoName(""); var index=0 }
struct Ref { var alias="", name=""; var steps: [Step]=[] }
final class Expr {
    var kind="", token: Token, text="", ref=Ref(), attrs: [(KivoName,Expr)]=[]
    var statements: [Stmt]=[], items: [(KivoName?,Expr)]=[]
    init(_ kind:String,_ token:Token) { self.kind=kind;self.token=token }
    func with(_ a:[(KivoName,Expr)]) -> Expr { attrs=a+attrs;return self }
}
struct Stmt {
    var kind:String, token:Token
    var name=KivoName(""), value:Expr?=nil, ref=Ref(), path="", alias="", names:[String]=[], exported=false
}
final class Parser {
    let ts:[Token], limits:Limits
    var i=0, depth=0
    init(_ tokens:[Token],_ limits:Limits) { ts=tokens.filter{$0.kind != "comment"};self.limits=limits }
    func peek(_ n:Int=0)->Token { ts[min(i+n,ts.count-1)] }
    func take()->Token { let t=peek();if t.kind != "end" { i+=1 };return t }
    func isK(_ k:String)->Bool { peek().kind==k }
    func accept(_ k:String)->Bool { if isK(k) { _=take();return true };return false }
    func word(_ w:String,_ n:Int=0)->Bool { peek(n).kind=="id" && peek(n).text==w }
    func bad(_ m:String)->KivoError { KivoError("SYNTAX","parse",m,peek().start,peek().end) }
    func need(_ k:String) throws { if !accept(k) { throw bad("expected "+k) } }
    func enter() throws { depth+=1;if depth>limits.nesting { throw KivoError("RESOURCE","parse","nesting exceeded") } }
    func lines() { while accept("nl") {} }
    func boundary(_ punct:[String]) throws {
        var found=false;while accept("nl") { found=true }
        if punct.contains(peek().kind) { _=take();lines();found=true }
        if !found { throw bad("expected separator") }
    }
    func name() throws -> KivoName {
        let t=take();guard ["id","str"].contains(t.kind) else { throw bad("expected name") }
        if t.kind=="id" && accept(":") {
            let u=take();guard ["id","str"].contains(u.kind) else { throw bad("expected qualified name") }
            return KivoName(u.text,t.text)
        };return KivoName(t.text)
    }
    func reference(_ start:Token) throws -> Ref {
        let t=take();guard t.kind=="id" && t.start==start.end else { throw bad("reference must be contiguous") }
        var r=Ref(name:t.text),end=t.end
        if isK(":") && peek().start==end {
            _=take();let u=take();guard u.kind=="id" && u.start==end+1 else { throw bad("invalid import reference") }
            r.alias=r.name;r.name=u.text;end=u.end
        }
        while (isK(".") || isK("[")) && peek().start==end {
            let mark=take(),attr=accept("@"),u=take()
            guard u.start==mark.end+(attr ? 1 : 0) else { throw bad("selector must be contiguous") }
            if mark.kind=="." {
                guard u.kind=="id" else { throw bad("invalid selector") }
                var key=KivoName(u.text);end=u.end
                if isK(":") && peek().start==end {
                    _=take();let v=take()
                    guard ["id","str"].contains(v.kind) && v.start==end+1 else { throw bad("invalid selector") }
                    key=KivoName(v.text,u.text);end=v.end
                }
                r.steps.append(Step(kind:attr ? "attribute":"property",name:key))
            } else {
                if u.kind=="str" { r.steps.append(Step(kind:attr ? "attribute":"property",name:KivoName(u.text))) }
                else if !attr && u.kind=="num",let ix=Int(u.raw),ix>=0,u.raw.allSatisfy({$0.isNumber}),u.raw=="0" || !u.raw.hasPrefix("0") {
                    r.steps.append(Step(kind:"index",index:ix))
                } else { throw bad("invalid selector") }
                let close=take();guard close.kind=="]" && close.start==u.end else { throw bad("invalid selector closing") };end=close.end
            }
        };return r
    }
    func attributes() throws -> [(KivoName,Expr)] {
        try need("(");try enter();defer { depth-=1 };lines()
        var a:[(KivoName,Expr)]=[]
        while !isK(")") {
            try need("@");let n=try name(),nested=isK("(") ? try attributes() : []
            try need("=");let v=try value().with(nested);a.append((n,v))
            if !isK(")") { try boundary([","]) }
        }
        if a.isEmpty { throw bad("empty attributes") };_=take();return a
    }
    func named() -> Bool {
        var n=0;guard ["id","str"].contains(peek(n).kind) else { return false };n+=1
        if peek(n).kind==":" { n+=1;guard ["id","str"].contains(peek(n).kind) else { return false };n+=1 }
        if peek(n).kind=="(" {
            var d=0
            repeat { let k=peek(n).kind;n+=1;if k=="end" { return false };if k=="(" { d+=1 };if k==")" { d-=1 } } while d != 0
        }
        return ["=",":=","{"].contains(peek(n).kind)
    }
    func selective()->Bool {
        if peek(1).kind != "{" { return false };var n=1,d=0
        repeat { let k=peek(n).kind;n+=1;if k=="end" { return false };if k=="{" { d+=1 };if k=="}" { d-=1 } } while d != 0
        return word("from",n)
    }
    func value() throws -> Expr {
        let a=isK("(") ? try attributes() : [],t=peek()
        if accept("{") {
            try enter();defer { depth-=1 };let v=Expr("object",t);v.statements=try statements("}",false)
            try need("}");v.attrs=a;return v
        }
        if accept("[") {
            try enter();defer { depth-=1 };lines();let v=Expr("array",t);v.attrs=a
            while !isK("]") {
                if isK("...") { let p=take(),e=Expr("spread",p);e.ref=try reference(p);v.items.append((nil,e)) }
                else if named() {
                    let n=try name(),z=isK("(") ? try attributes() : [];if isK(":=") { throw bad("override requires an object member") };_=accept("=");v.items.append((n,try value().with(z)))
                } else { v.items.append((nil,try value())) }
                if !isK("]") { try boundary([","]) }
            };_=take();return v
        }
        if accept("$") { let v=Expr("ref",t);v.ref=try reference(t);v.attrs=a;return v }
        if ["str","multi","num"].contains(t.kind) || t.kind=="id" && ["true","false","null"].contains(t.text) {
            _=take();let v=Expr("scalar",t);v.attrs=a;return v
        }
        throw bad("expected value")
    }
    func statements(_ end:String="end",_ root:Bool=true) throws -> [Stmt] {
        var out:[Stmt]=[],content=false;lines()
        while !isK(end) {
            var exported=false
            if root && word("pub") && (word("define",1) || word("import",1)) {
                _=take();exported=true;if word("import") && !selective() { throw bad("only selective imports may be exported") }
            }
            let t=peek();var st=Stmt(kind:"",token:t);st.exported=exported
            if t.kind=="end" { throw bad("unexpected end") }
            if word("define") && peek(1).kind=="id" {
                _=take();st.kind="define";st.name=KivoName(take().text)
                if !accept("=") && !isK("{") { throw bad("expected definition") };st.value=try value()
            } else if word("namespace") && peek(1).kind=="id" {
                _=take();st.kind="namespace";st.name=KivoName(take().text);try need("=")
                let u=take();if u.kind != "str" { throw bad("expected URI") };st.path=u.text
            } else if word("import") && (peek(1).kind=="str" || selective()) {
                _=take();st.kind="import"
                if accept("{") {
                    repeat { let n=take();if n.kind != "id" { throw bad("expected imported name") };st.names.append(n.text) } while accept(",")
                    try need("}");if !word("from") { throw bad("expected from") };_=take()
                }
                let p=take();if p.kind != "str" { throw bad("expected import path") };st.path=p.text
                if st.names.isEmpty { if !word("as") { throw bad("expected as") };_=take()
                    let a=take();if a.kind != "id" { throw bad("expected alias") };st.alias=a.text }
            } else if root && word("schema") && ["{","str"].contains(peek(1).kind) {
                _=take();st.kind="schema"
                if isK("str") { st.path=take().text } else { st.value=try value() }
            } else if accept("...") { st.kind="spread";st.ref=try reference(t);content=true }
            else if !root && accept("@") {
                st.kind="attribute";st.name=try name();let a=isK("(") ? try attributes() : []
                try need("=");st.value=try value().with(a)
            } else if word("override") && ["id","str"].contains(peek(1).kind) {
                _=take();st.kind="override";st.name=try name();try need("=");st.value=try value();content=true
            } else if named() {
                st.name=try name();let a=isK("(") ? try attributes() : []
                if isK(":=") && !a.isEmpty { throw bad("override cannot have header attributes") }
                st.kind=accept(":=") ? "override" : "property";if st.kind=="property" { _=accept("=") }
                st.value=try value().with(a);content=true
            } else if root && !content { st.kind="root";st.value=try value() }
            else { throw bad("expected declaration") }
            out.append(st)
            if st.kind=="root" { lines();if !isK(end) { throw bad("unexpected root content") };break }
            if !isK(end) { try boundary(root ? [";"] : [",",";"]) }
        };return out
    }
}
