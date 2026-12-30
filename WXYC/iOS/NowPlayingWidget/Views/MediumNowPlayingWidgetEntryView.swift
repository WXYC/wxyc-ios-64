//
//  MediumNowPlayingWidgetEntryView.swift
//  WXYC
//
//  Medium widget family layout.
//
//  Created by Jake Bromberg on 11/25/25.
//  Copyright © 2025 WXYC. All rights reserved.
//

import Playlist
import SwiftUI
import WidgetKit

struct MediumNowPlayingWidgetEntryView: NowPlayingWidgetEntryView {
    var entry: NowPlayingTimelineEntry
    
    var body: some View {
        let limits = entry.lineLimits

        ZStack(alignment: .leading) {
            background
            
            HStack(alignment: .center) {
                if entry.programLeads {
                    ProgramArtwork(entry: entry, size: 90)
                } else {
                    self.artwork
                        .clipShape(.rect(cornerRadius: 10))
                        .aspectRatio(contentMode: .fit)
                }

                VStack(alignment: .leading, spacing: 6) {
                    if entry.programLeads, let headline = entry.headline {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(headline.program.name)
                                .font(.headline)
                                .lineLimit(limits.leading)
                            Text(headline.person)
                                .font(.subheadline)
                                .lineLimit(limits.trailing)
                            if let supporting = entry.supportingLine {
                                Text(supporting)
                                    .font(.caption)
                                    .lineLimit(limits.supporting)
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            if let headline = entry.headline {
                                // The program line: an 18-point tile above the artist while one of its songs is current.
                                HStack(spacing: 4) {
                                    ProgramArtwork(entry: entry, size: 18)
                                    Text(headline.program.name)
                                        .font(.caption)
                                        .lineLimit(limits.context)
                                }
                            }
                            if let guestLine = entry.guestLine {
                                Text(guestLine)
                                    .font(.caption)
                                    .lineLimit(limits.context)
                            }
                            SongInfoColumn(
                                song: entry,
                                leadingField: .artistName,
                                leadingFont: .headline,
                                trailingFont: .subheadline,
                                leadingLineLimit: limits.leading,
                                trailingLineLimit: limits.trailing,
                                spacing: 2
                            ) { EmptyView() }
                        }
                    }

                    PlayButton()
                        .layoutPriority(1)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .safeAreaPadding()
        .containerBackground(Color.clear, for: .widget)
    }
}
