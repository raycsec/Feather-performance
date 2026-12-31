import SwiftUI
import NukeUI

/// Only subscribed-source icon callers provide a source URL. Browse suggestions,
/// screenshots, news and other arbitrary responses remain in the private pipeline.
struct SubscribedIcon<Content: View>: View {
    let url:URL
    let source:URL?
    @ViewBuilder var content:(Image?) -> Content
    @State private var result:UIImage?
    @State private var completed:String?

    var body:some View {
        if let source,PublicSourceArtwork.candidate(source,url) {
            let id=source.absoluteString+"\n"+url.absoluteString
            Group {
                if completed==id,let result {content(Image(uiImage:result))}
                else if completed==id {native}
                else {content(nil)}
            }.task(id:id) {
                let data=await PublicSourceArtwork.thumbnail(source,url)
                guard !Task.isCancelled else {return}
                result=data.flatMap {UIImage(data:$0)}
                completed=id
            }
        } else {native}
    }
    private var native:some View {LazyImage(url:url) {state in content(state.image)}}
}
