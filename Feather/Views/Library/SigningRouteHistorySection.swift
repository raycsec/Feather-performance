import SwiftUI
import CoreData

// The source identity and optional route travel in the SAME presentation item. A SwiftUI
// sheet must not capture a nil/stale separate @State value and bypass the route checkpoint.
struct SigningPresentation:Identifiable {
    let id=UUID()
    let app:AnyApp
    let routeID:UUID?
}
struct FilesRoutePresentation:Identifiable {
    let id=UUID()
    let routeID:UUID?
}

// Shared exact-version lookup for the Library and global task history. No fallback to the latest bundle.
extension LibraryFollowUp {
    @MainActor func target() throws -> (app:AnyApp,signRoute:UUID?) {
        func exact<T:NSManagedObject>(_ req:NSFetchRequest<T>,_ uuid:String)throws->T {
            req.predicate=NSPredicate(format:"uuid == %@",uuid);req.fetchLimit=2
            let rows=try Storage.shared.context.fetch(req)
            guard rows.count==1,let item=rows.first,!item.isDeleted else {throw RouteProblem.unexpected}
            return item
        }
        switch self {
        case .installSigned(let uuid): let app:Signed=try exact(Signed.fetchRequest(),uuid);return (AnyApp(base:app),nil)
        case .installImported(let uuid): let app:Imported=try exact(Imported.fetchRequest(),uuid);return (AnyApp(base:app),nil)
        case .signImported(let uuid,let route): let app:Imported=try exact(Imported.fetchRequest(),uuid);return (AnyApp(base:app),route)
        }
    }
}

/// Distinguish concurrent rows without persisting or publishing source names/paths. An already
/// committed display name is looked up only for this local view; the route ID also distinguishes
/// multiple attempts for the same version, or transfers not yet identified by the library.
struct SigningRouteLabel:View {
    let route:SigningRoute
    @State private var localName:String?
    var body:some View {
        VStack(alignment:.leading,spacing:3) {
            if let localName { Text(verbatim:localName).font(.headline).lineLimit(2) }
            Text(verbatim:RouteWords.heading(route.phase))
            HStack {
                Text(route.created,style:.time)
                Text(verbatim:String(route.id.uuidString.prefix(8))).monospaced()
            }.foregroundStyle(.secondary).font(.caption)
        }
        .task(id:route.importedID) { @MainActor in
            localName=nil
            guard let id=route.importedID else {return}
            let q: NSFetchRequest<Imported>=Imported.fetchRequest()
            q.predicate=NSPredicate(format:"uuid == %@",id.uuidString);q.fetchLimit=2
            guard let rows=try? Storage.shared.context.fetch(q),rows.count==1,let name=rows.first?.name else {return}
            localName=String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(120))
        }
    }
}

struct SigningRouteHistorySection:View {
    @ObservedObject private var routes=SigningRoutes.shared
    @State private var selection:SigningRoute?
    @State private var followUp:LibraryFollowUp?
    @State private var signApp:SigningPresentation?
    @State private var installApp:AnyApp?
    @State private var missing=false

    var body:some View {
        if !routes.records.isEmpty || routes.unavailable {
            Section(RouteWords.text("Files signing routes")) {
                if routes.unavailable {
                    Button(RouteWords.text("Reload")) {routes.refresh()}
                }
                ForEach(routes.records) { route in
                    Button {
                        selection=route
                    } label: {
                        SigningRouteLabel(route:route)
                    }
                }
            }
            .sheet(item:$selection,onDismiss:openFollowUp) { route in
                SignFromFilesView(routeID:route.id) { followUp=$0 }.showingJobProgress()
            }
            .fullScreenCover(item:$signApp) { item in
                // Routes never invoke the post-sign automatic install option.
                SigningView(app:item.app.base,routeID:item.routeID,onInstallAfterSigning:{_ in}).showingJobProgress()
            }
            .sheet(item:$installApp) { app in
                InstallPreviewView(app:app.base,isSharing:false).showingJobProgress()
            }
            .alert(RouteWords.text("Route not found. No other item was selected."),isPresented:$missing) {
                Button(TaskWords.text("Done")) {}
            }
        }
    }

    private func openFollowUp() {
        guard let next=followUp else {return}
        followUp=nil
        do {
            let target=try next.target()
            if let route=target.signRoute {signApp=SigningPresentation(app:target.app,routeID:route)}
            else {installApp=target.app}
        } catch {missing=true}
    }
}
