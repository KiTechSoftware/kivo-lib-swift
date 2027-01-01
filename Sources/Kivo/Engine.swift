import Foundation

public enum Kivo {
    public static func read(_ source:String) throws -> KivoDocument {
        try Resolver(Limits(),[:]).read(source)
    }
    public static func canonical(_ document:KivoDocument)->String { Values.canonical(document.root) }
    public static func format(_ source:String, mode:String="standard") throws -> String {
        try Formatting.format(source,mode,Limits())
    }
    public static func execute(_ request:[String:Any])->[String:Any] {
        guard let source=request["source"] as? String, let op=request["operation"] as? String else { return ["error":"Invalid request"] }
        guard ["read","canonical","format","validate","schema"].contains(op) else { return ["error":"Unknown operation"] }
        var limits=Limits()
        if let d=request["limits"] as? [String:Int] {
            let paths:[String:WritableKeyPath<Limits,Int>]=[
                "sourceBytes":\.sourceBytes,"nesting":\.nesting,"tokens":\.tokens,"visits":\.visits,
                "expansionBytes":\.expansionBytes,"numericDigits":\.numericDigits,"decimalExponent":\.decimalExponent,
                "commentDepth":\.commentDepth,"importedDocuments":\.importedDocuments,"importDepth":\.importDepth,
                "aggregateBytes":\.aggregateBytes,"aggregateTokens":\.aggregateTokens,
                "patternLength":\.patternLength,"patternRepetition":\.patternRepetition,
                "patternWork":\.patternWork,"schemaApplications":\.schemaApplications]
            for (k,v) in d { if let p=paths[k] { limits[keyPath:p]=max(0,v) } }
        }
        func resource(_ path:String) throws -> String {
            let auth=request["authority"] as? [String:Any] ?? [:]
            guard (auth["schemas"] as? [String] ?? []).contains(path) else { throw KivoError("AUTHORITY","schema","schema access denied") }
            let rs=request["resources"] as? [[String:Any]] ?? []
            guard let s=rs.first(where:{ $0["kind"] as? String=="schema" && $0["identity"] as? String==path })?["content"] as? String else {
                throw KivoError("IMPORT","schema","schema unavailable")
            };return s
        }
        do {
            let doc=try Resolver(limits,request).read(source), validation=Validation(limits)
            if op=="validate" || op=="schema" {
                func native(_ s:KivoValue) throws {
                    if op=="schema" { try validation.check(s) } else { try validation.native(doc.root,s) }
                }
                for (s,p) in doc.schemas {
                    if let s=s { try native(s) } else if let p=p { try native(Resolver(limits,request).read(resource(p)).root) }
                }
                for a in request["schemas"] as? [[String:Any]] ?? [] {
                    let content=try (a["resource"] as? String).map(resource)
                    if a["format"] as? String=="kivo" {
                        guard let s=content ?? a["inline"] as? String else { throw validation.bad() }
                        try native(Resolver(limits,request).read(s).root)
                    } else if a["format"] as? String=="json" {
                        let mapping=(request["mapping"] as? [String:Any])?["profile"] as? String ?? request["mapping"] as? String
                        guard mapping=="json-compatible" else { throw KivoError("REPRESENTATION","validate","JSON mapping required") }
                        var schema=a["inline"]
                        if let content=content { schema=try? JSONSerialization.jsonObject(with:Data(content.utf8),options:.fragmentsAllowed) }
                        try validation.json(doc.root,schema)
                    } else { throw validation.bad() }
                }
                if !validation.errors.isEmpty { validation.sorted();return ["diagnostics":validation.errors] }
            }
            let native=Values.envelope(doc.root)
            if op=="canonical" { return ["native":native,"text":Values.canonical(doc.root)] }
            if op=="format" {
                let mode=request["mode"] as? String ?? "standard"
                return ["native":native,"text":try Formatting.format(source,mode.isEmpty ? "standard" : mode,limits)]
            }
            return ["native":native]
        } catch let e as KivoError {
            var d:[String:Any]=["code":"KIVO_"+e.code,"phase":e.phase,"path":[],"message":e.message]
            if e.code=="SYNTAX" {
                func byte(_ i:Int)->Int { String(source.unicodeScalars.prefix(max(0,i))).utf8.count }
                let a=e.start ?? 0,b=e.end ?? a
                d["source"]="<input>";d["span"]=["start":e.phase=="parse" ? byte(a) : a,"end":e.phase=="parse" ? byte(b) : b]
            }
            return ["diagnostics":[d]]
        } catch { return ["error":"Invalid request"] }
    }
}
