import Foundation
@main enum Addresses {
    static func main() throws {
        let ordinary="https://github.com/acme/app/releases/download/v1/F.ipa"
        let signed="https://example.com/file?id=te%2Fst%2B%2F&x=%2520"
        for input in [ordinary,signed,"HTTP://localhost:8080/asset","https://例子.example/X%20Y","https://host.invalid/object?asset=ipa","https://github.com/acme/app/releases/latest/download/F.ipa"] {
            let picked=try PackageDownloadAddress.manual(" \n"+input+"\t")
            precondition(picked.absoluteString==URL(string:input)!.absoluteString)
        }
        for bad in ["","example.com/file.ipa","/archive.ipa","file:///tmp/file.ipa","ftp://example.com/A","https://host.invalid/inner space","https://host.invalid:99999/a","https://github.com/acme/app/releases","https://github.com/acme/app/releases/tag/v1","https://github.com/acme/app/releases/latest","https://www.github.com/acme/app/releases/tag/v1",String(repeating:" ",count:32_768)+ordinary]{
            precondition((try? PackageDownloadAddress.manual(bad)) == nil)
        }
        let encoded=signed.addingPercentEncoding(withAllowedCharacters:.alphanumerics)!
        for wrapper in ["feather://install/"+signed,"feather://install/"+encoded,"feather://install?url="+encoded] {
            let resolved=try PackageDownloadAddress.external(URL(string:wrapper)!)
            precondition(resolved.absoluteString==signed)
        }
        for wrapper in ["feather://source/https://host.invalid/install/"+ordinary,"feather://install/http://x.invalid/public","feather://install?url="+encoded+"&url="+encoded,"feather://install/https://github.com/acme/app/releases/tag/v1","https://example.com/install/"+ordinary]{
            precondition((try? PackageDownloadAddress.external(URL(string:wrapper)!))==nil)
        }
        let latest=URL(string:ordinary)!,old=URL(string:signed)!
        let choose=PackageDownloadAddress.sourceRowKey
        precondition(choose("row","V1","V1",latest,latest)=="row")
        precondition(choose("row","V0","V1",old,latest) != "row")
        precondition(choose("row","V1","V1",old,latest) != "row")
        print("PASS: exact signed query routing, direct vs release page, cold-link confirmation input, ordinary sources and distinct versions")
    }
}
