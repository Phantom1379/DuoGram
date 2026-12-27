// MARK: - 16. Websites & Broad Crawl Manager

struct SourcesManagerView: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Binding var showAddSheet: Bool
    @State private var showICloudFolderPicker: Bool = false
    @State private var showBackupExporter: Bool = false
    @State private var showBackupImporter: Bool = false

    var body: some View {
        List {
            // Crawl Depth & Uncensored Configuration Section
            Section {
                Toggle(isOn: $store.uncensoredMode) {
                    VStack(alignment: .leading) {
                        Text("Uncensored Mode")
                            .font(.subheadline.weight(.medium))
                        Text("No content filters, SafeSearch blocks, or domain restrictions")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Stepper(
                    value: $store.subsequentPagesPerSite,
                    in: 10...50,
                    step: 2
                ) {
                    VStack(alignment: .leading) {
                        Text("Subsequent Pages: \(store.subsequentPagesPerSite)")
                            .font(.subheadline.weight(.medium))
                        Text("Automatically opens at least 10 linked pages per URL")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $store.allowCrossDomainCrawl) {
                    VStack(alignment: .leading) {
                        Text("Cross-Domain Discovery")
                            .font(.subheadline.weight(.medium))
                        Text("Follow links to external websites during broad scan")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Broad Scan & Uncensored Settings")
            }

            // iCloud Drive Folder Auto Backup & Restore Section
            Section {
                Button {
                    showICloudFolderPicker = true
                } label: {
                    HStack {
                        Label(
                            store.iCloudFolderName == nil ? "Choose iCloud Folder" : "Folder: \(store.iCloudFolderName!)",
                            systemImage: "icloud.and.arrow.up"
                        )
                        Spacer()
                        if store.isCloudSyncing {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(store.iCloudFolderName == nil ? "Select" : "Change")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if store.iCloudFolderName != nil {
                    Toggle("Auto Backup & Restore", isOn: $store.autoCloudSyncEnabled)

                    if let lastDate = store.lastCloudBackupDate {
                        HStack {
                            Text("Last Synced")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(lastDate.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 12) {
                        Button {
                            Task { await store.performCloudBackupNow(silent: false) }
                        } label: {
                            Label("Backup Now", systemImage: "arrow.up.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            Task { await store.restoreFromICloudFolderNow() }
                        } label: {
                            Label("Restore", systemImage: "arrow.down.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }

                    Button(role: .destructive) {
                        store.disconnectICloudFolder()
                    } label: {
                        Label("Disconnect iCloud Folder", systemImage: "icloud.slash")
                    }
                }

                if let err = store.lastCloudError {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                // Guaranteed manual JSON Export / Import fallback
                HStack(spacing: 12) {
                    Button {
                        showBackupExporter = true
                    } label: {
                        Label("Export JSON", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        showBackupImporter = true
                    } label: {
                        Label("Import JSON", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            } header: {
                Text("iCloud Auto Backup & Restore")
            } footer: {
                Text("Once you choose an iCloud Drive folder, DuoGram automatically backs up your websites, favorites, and settings to DuoGramBackup.json off the main thread and automatically downloads & restores it on launch.")
            }

            // Added Websites List (Favorites Pinned First)
            Section {
                ForEach(store.sortedSources) { source in
                    HStack(spacing: 12) {
                        Button {
                            store.toggleSourceEnabled(source)
                        } label: {
                            Image(systemName: source.isEnabled ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(source.isEnabled ? .green : .secondary)
                                .font(.title3)
                        }
                        .buttonStyle(.plain)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                if source.isFavorite {
                                    Image(systemName: "star.fill")
                                        .font(.caption)
                                        .foregroundStyle(.yellow)
                                }
                                Text(source.displayName)
                                    .font(.headline)
                            }
                            Text(source.rawURLString)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if source.pagesScannedCount > 0 {
                                Text("Scanned \(source.pagesScannedCount) pages • \(source.mediaFoundCount) media")
                                    .font(.caption2)
                                    .foregroundStyle(.blue)
                            }
                            if let err = source.lastError {
                                Text(err)
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                                    .lineLimit(1)
                            }
                        }

                        Spacer()

                        Button {
                            store.toggleFavoriteSource(source)
                        } label: {
                            Image(systemName: source.isFavorite ? "star.fill" : "star")
                                .foregroundStyle(source.isFavorite ? .yellow : .secondary)
                        }
                        .buttonStyle(.borderless)

                        Button {
                            store.scanSingleSource(source)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            store.removeSource(source)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button {
                            store.toggleFavoriteSource(source)
                        } label: {
                            Label(source.isFavorite ? "Unfavorite" : "Favorite", systemImage: "star.fill")
                        }
                        .tint(.yellow)
                    }
                }
            } header: {
                Text("Websites (\(store.sources.count))")
            }
        }
        .fileImporter(
            isPresented: $showICloudFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let folderURL = urls.first {
                    store.handleSelectedICloudFolder(folderURL)
                }
            case .failure(let error):
                store.lastCloudError = error.localizedDescription
                store.showToast("Folder selection failed: \(error.localizedDescription)")
            }
        }
        .fileExporter(
            isPresented: $showBackupExporter,
            document: DuoGramBackupDocument(payload: store.makeCurrentBackupPayload()),
            contentType: .json,
            defaultFilename: "DuoGramBackup"
        ) { result in
            switch result {
            case .success:
                store.showToast("Exported DuoGramBackup.json")
            case .failure(let error):
                store.lastCloudError = error.localizedDescription
                store.showToast("Export failed: \(error.localizedDescription)")
            }
        }
        .fileImporter(
            isPresented: $showBackupImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let fileURL = urls.first {
                    store.importBackupFile(from: fileURL)
                }
            case .failure(let error):
                store.lastCloudError = error.localizedDescription
                store.showToast("Import failed: \(error.localizedDescription)")
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAddSheet = true
                } label: {
                    Label("Add Website", systemImage: "plus")
                }
            }
        }
    }
}

// MARK: - 17. Add Website Sheet & Saved View

struct AddWebsiteSheet: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Environment(\.dismiss) private var dismiss

    @State private var urlInput: String = ""
    @State private var nameInput: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Website URL") {
                    TextField("https://example.com", text: $urlInput)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField("Custom Label (Optional)", text: $nameInput)
                }

                Section {
                    Label(
                        "DuoGram will automatically open this URL and scan at least \(store.subsequentPagesPerSite) subsequent linked pages to populate your feed.",
                        systemImage: "sparkles"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Add Website")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add & Scan") {
                        store.addWebsite(urlString: urlInput, customName: nameInput)
                        dismiss()
                    }
                    .disabled(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

struct SavedMediaView: View {
    @EnvironmentObject private var store: MediaFeedStore
    @State private var selectedSegment: Int = 0

    private var displayedItems: [ScrapedMediaItem] {
        if selectedSegment == 0 {
            return store.favoriteItems
        }
        return store.items.filter { $0.isBookmarked }
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                Picker("Collection", selection: $selectedSegment) {
                    Text("Favorites (\(store.favoriteItems.count))").tag(0)
                    Text("Bookmarks").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)

                if displayedItems.isEmpty {
                    ContentUnavailableView(
                        selectedSegment == 0 ? "No Favorites Yet" : "No Bookmarks",
                        systemImage: selectedSegment == 0 ? "heart" : "bookmark",
                        description: Text(
                            selectedSegment == 0
                            ? "Tap the heart on any image, GIF, or video to save it to your persistent Favorites and sync it to iCloud."
                            : "Bookmark items from your feed to keep them here."
                        )
                    )
                } else {
                    ScrollView {
                        AdaptiveGridFeed(items: displayedItems, containerWidth: geo.size.width)
                    }
                }
            }
        }
        .navigationTitle("Favorites")
    }
}

struct EmptyFeedPlaceholder: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Binding var showAddWebsiteSheet: Bool

    var body: some View {
        ContentUnavailableView {
            Label("Your Feed is Empty", systemImage: "photo.stack")
        } description: {
            Text("Scan your websites to pull images, animated GIFs, and videos across 10+ linked pages per site.")
        } actions: {
            HStack(spacing: 12) {
                Button("Scan Websites") {
                    store.scanAllEnabledSources()
                }
                .buttonStyle(.borderedProminent)

                Button("Add Website") {
                    showAddWebsiteSheet = true
                }
                .buttonStyle(.bordered)
            }
        }
    }
}