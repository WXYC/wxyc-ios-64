//
//  Header.swift
//  WXYC
//
//  Header component for widget layouts.
//
//  Created by Jake Bromberg on 11/25/25.
//  Copyright © 2025 WXYC. All rights reserved.
//

import SwiftUI

struct Header: View {
    static let artSize: CGFloat = 100

    var entry: NowPlayingTimelineEntry

    var body: some View {
        let limits = entry.lineLimits

        HStack(alignment: .center) {
            if let artwork = entry.artwork {
                artwork
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 10))
                    .frame(width: Self.artSize, height: Self.artSize)
            } else {
                Image.logo
                    .frame(width: Self.artSize, height: Self.artSize, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 6) {
                SongInfoColumn(
                    song: entry,
                    leadingField: .artistName,
                    leadingFont: .headline,
                    trailingFont: .subheadline,
                    leadingLineLimit: limits.leading,
                    trailingLineLimit: limits.trailing,
                    spacing: 2
                ) { EmptyView() }

                PlayButton()
                    .layoutPriority(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
