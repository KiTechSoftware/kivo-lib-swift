import Foundation

enum Formatting {
    static func format(_ source:String,_ mode:String,_ limits:Limits) throws -> String {
        if !["standard","inline","compact"].contains(mode) { throw KivoError("SYNTAX","format","unknown mode") }
        let ts=try Syntax.scan(source,limits);_=try Parser(ts,limits).statements()
        let scalars=Array(source.unicodeScalars)
        func sub(_ a:Int,_ b:Int)->String { String(String.UnicodeScalarView(scalars[a..<b])) }
        func open(_ k:String)->Bool { ["{","[","("].contains(k) }
        func close(_ k:String)->Bool { ["}","]",")"].contains(k) }
        func line(_ t:Token)->Bool { t.kind=="comment" && (t.raw.hasPrefix("#") || t.raw.hasPrefix("//")) }
        let sig=ts.indices.filter{ !["nl","end","comment",",",";"].contains(ts[$0].kind) }
        var selectors=Set<Int>(),path=false
        for j in sig.indices {
            let t=ts[sig[j]]
            if j>0 && ts[sig[j-1]].end != t.start { path=false }
            if ["$","..."].contains(t.kind) { path=true;continue }
            if path {
                if t.kind=="[" { selectors.insert(j) }
                else if !["]",".","@",":","id","str","num"].contains(t.kind) { path=false }
            }
        }
        var multi=[Int:Bool](),opens:[Int]=[]
        for j in sig.indices {
            let k=ts[sig[j]].kind
            if open(k) { opens.append(j) }
            else if close(k),let a=opens.popLast() {
                let hard=ts[(sig[a]+1)..<sig[j]].contains{ $0.kind=="multi" || line($0) || $0.kind=="comment" && $0.raw.contains("\n") }
                multi[a] = !selectors.contains(a) && (mode=="standard" || mode=="inline" && hard)
            }
        }
        var out="",stack:[Bool]=[]
        func newline(_ d:Int,_ n:Int=1) { out+=String(repeating:"\n",count:n)+String(repeating:"    ",count:d) }
        func comments(_ a:Int,_ z:Int,_ first:Int,_ last:Int,_ d:Int,_ force:Bool) {
            var cursor=a,wrote=false
            for t in ts[first..<last] where t.kind=="comment" {
                let n=sub(cursor,t.start).unicodeScalars.filter{$0=="\n"}.count
                if n>0 { if cursor != a || !out.isEmpty { newline(d,n) } }
                else if !out.isEmpty && (t.start>cursor || mode != "compact") { out+=" " }
                out+=t.raw;cursor=t.end;wrote=true
            }
            if wrote {
                let n=sub(cursor,z).unicodeScalars.filter{$0=="\n"}.count
                if n>0 || force { newline(d,max(n,1)) } else if z<scalars.count { out+=" " }
            }
        }
        if sig.isEmpty { comments(0,scalars.count,0,ts.count,0,false) }
        else {
            comments(0,ts[sig[0]].start,0,sig[0],0,false)
            for j in sig.indices {
                let t=ts[sig[j]]
                if j>0 {
                    let pi=sig[j-1],p=ts[pi],gap=ts[(pi+1)..<sig[j]]
                    let boundary=gap.contains{["nl",",",";"].contains($0.kind)},comment=gap.contains{$0.kind=="comment"}
                    let d=stack.count-(close(t.kind) && !stack.isEmpty ? 1 : 0),m=stack.last ?? false
                    if comment {
                        if boundary && !open(p.kind) && !close(t.kind) {
                            if !stack.isEmpty { out+="," } else if mode=="compact" && !gap.contains(where:line) { out+=";" }
                        }
                        comments(p.end,t.start,pi+1,sig[j],d,m && (open(p.kind) || close(t.kind) || boundary) || stack.isEmpty && boundary && mode != "compact")
                    } else if close(t.kind) { if !open(p.kind) && m { newline(d) } }
                    else if open(p.kind) { if m { newline(d) } }
                    else if boundary {
                        if d==0 { if mode=="compact" { out+=";" } else { newline(0) } }
                        else if m { out+=",";newline(d) } else { out+=","+(mode=="compact" ? "" : " ") }
                    } else {
                        var space=true
                        if t.kind=="[" && selectors.contains(j) { space=false }
                        else if ["=",":=","(","{","["].contains(t.kind) || ["=",":="].contains(p.kind) { space=mode != "compact" }
                        else if [":","."].contains(t.kind) || [":",".","@","$","..."].contains(p.kind) { space=false }
                        if space { out+=" " }
                    }
                }
                if close(t.kind) && !stack.isEmpty { _=stack.popLast() }
                out+=t.raw;if open(t.kind) { stack.append(multi[j] ?? false) }
            }
            let last=sig.last!;comments(ts[last].end,scalars.count,last+1,ts.count,0,false)
        }
        if !out.hasSuffix("\n") { out+="\n" }
        if out.utf8.count>limits.expansionBytes { throw KivoError("RESOURCE","format","output budget exceeded") };return out
    }
}
