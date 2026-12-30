import SwiftUI
import CoreData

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

struct SigningRouteHistorySection:View {
    @ObservedObject private var routes=SigningRoutes.shared
    @State private var selection:SigningRoute?
    @State private var followUp:LibraryFollowUp?
    @State private var signApp:AnyApp?
    @State private var installApp:AnyApp?
    @State private var signRoute:UUID?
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
                        VStack(alignment:.leading) {
                            Text(verbatim:RouteWords.heading(route.phase))
                            Text(route.created,style:.date).foregroundStyle(.secondary).font(.caption)
                        }
                    }
                }
            }
            .sheet(item:$selection,onDismiss:openFollowUp) { route in
                SignFromFilesView(routeID:route.id) { followUp=$0 }.showingJobProgress()
            }
            .fullScreenCover(item:$signApp) { app in
                // Routes never invoke the post-sign automatic install option.
                SigningView(app:app.base,routeID:signRoute,onInstallAfterSigning:{_ in}).showingJobProgress()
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
            if let route=target.signRoute {signRoute=route;signApp=target.app}
            else {installApp=target.app}
        } catch {missing=true}
    }
}
