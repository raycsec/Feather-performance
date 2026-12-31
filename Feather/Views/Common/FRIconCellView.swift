//
//  FRIconCellView.swift
//  NimbleKit
//
//  Created by samara on 3.05.2025.
//

import SwiftUI
import NukeUI
import NimbleViews

// MARK: - View
struct FRIconCellView: View {
	var title: String
	var subtitle: String
	var iconUrl: URL?
	var subscribedSource: URL? = nil
	var size: CGFloat = 56
	var isCircle: Bool = false
	
	// MARK: Body
	var body: some View {
		HStack(spacing: 18) {
			if let iconURL = iconUrl {
				SubscribedIcon(url: iconURL, source: subscribedSource) { image in
					if let image {
						image.appIconStyle(size: size, isCircle: isCircle)
					} else {
						standardIcon
					}
				}
			} else {
				standardIcon
			}
			
			NBTitleWithSubtitleView(
				title: title,
				subtitle: subtitle,
				linelimit: 0
			)
		}
	}
	
	var standardIcon: some View {
		FRPlaceholderSymbol(size: size)
	}
}
