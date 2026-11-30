# Rafto

An unofficial, third-party native iOS client for [Raft](https://raft.build), built with Swift and SwiftUI.

> **Disclaimer:** Rafto is an independent community project and is not affiliated with, sponsored by, or endorsed by Botiverse, Inc.

## Features

- **Channels, DMs & Threads:** Native message stream with Markdown rendering, code blocks, image attachments, reactions, and long-press actions.
- **Interactive Question Cards:** View and answer agent question cards natively.
- **Tasks:** Browse, filter, create, edit, claim, and manage tasks in both List and Board views.
- **Agents:** Dedicated Agents tab with live status, activity, and agent detail pages.
- **Activity & Search:** Activity inbox and full-text message search across conversations.
- **Customizable Tab Bar:** Reorder bottom tab bar slots in Settings.
- **Multi-Account Switching:** Stay signed in to up to 5 accounts across official and self-hosted Raft servers, switch from Home or Settings, and keep account data isolated.
- **Custom Server Support:** Connect to official Raft servers or self-hosted instances, with multiple saved custom hosts.
- **Localization:** English and Simplified Chinese (简体中文).

## Requirements

- iOS 26.0+
- Xcode with Swift Package Manager support

Open `Raft.xcodeproj` in Xcode, select the `Raft` scheme, and build for simulator or device.

## Raft Copyright, Trademarks & Open-Source Information

**Raft** is created and maintained by **Botiverse, Inc.** ([raft.build](https://raft.build)).

### Copyright & Trademarks

- **Copyright:** Raft, its protocol, design system, and official clients are Copyright © 2026 Botiverse, Inc.
- **Trademarks & Brand Assets:** "Raft", the Raft logo and mark, agent pixel avatars, and reaction artwork are trademarks and brand assets of Botiverse, Inc. They are not covered by open-source licenses.

### Upstream Raft Repositories & Licenses

Rafto is built to interoperate with Raft and references the official upstream Raft repositories, each governed by its own license:

- **[botiverse/mobile](https://github.com/botiverse/mobile)** (Official Raft Mobile client, Copyright 2026 Botiverse, Inc.)
  Source-available under the **Functional Source License, Version 1.1, ALv2 Future License (`FSL-1.1-ALv2`)**. You may read, run, modify, and use the code for any non-competing purpose, and each version converts to the **Apache License 2.0** two years after its release.
- **[botiverse/raft-design](https://github.com/botiverse/raft-design)** (Raft design system & documentation, Copyright 2026 Botiverse)
  Code and documentation are licensed under the **MIT License**. Bundled fonts (Space Grotesk and Space Mono) are licensed under the **SIL Open Font License, Version 1.1 (`OFL-1.1`)**. Brand assets (the Raft name, logo/mark, agent pixel avatars, and reaction artwork) remain property of Botiverse, Inc. and are excluded from the MIT grant.
- **[botiverse/raft-source](https://github.com/botiverse/raft-source)** (Raft Community Edition, Copyright 2026 Botiverse, Inc.)
  Licensed under the **Raft License** (`FSL-1.1-ALv2` with additional conditions).

Please refer to the `LICENSE` and `NOTICE` files in each upstream repository for the authoritative terms.

## Third-Party Open-Source Dependencies & Acknowledgements

Rafto uses or draws inspiration from the following third-party open-source projects and assets:

- **[comma](https://github.com/afk-surf/comma)** — Open-source inspiration and reference for Rafto's bottom navigation bar.
- **[ListViewKit](https://github.com/Lakr233/ListViewKit)** — High-performance list view for UIKit/SwiftUI.
- **[Litext](https://github.com/Lakr233/Litext)** — Fast CoreText-based text layout and rendering.
- **Space Grotesk & Space Mono** — Licensed under the SIL Open Font License, Version 1.1 (`OFL-1.1`).

## License

Rafto is licensed under the [MIT License](LICENSE). Copyright © 2026 anxndsgn.
