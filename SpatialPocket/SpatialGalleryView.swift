import SwiftUI
import Photos

enum GalleryFilter: String, CaseIterable {
    case all = "All"
    case photos = "Photos"
    case videos = "Videos"
}

struct SpatialGalleryView: View {
    @EnvironmentObject var appState: AppState
    @State private var filter: GalleryFilter = .all
    @State private var assets: [PHAsset] = []
    @State private var authStatus: PHAuthorizationStatus = .notDetermined
    @State private var thumbs: [String: UIImage] = [:]

    private let imageManager = PHCachingImageManager()
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 6)

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.08).ignoresSafeArea()

            VStack(spacing: 12) {
                HStack {
                    Text("Gallery")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundColor(.white)
                    Spacer()
                    HStack(spacing: 6) {
                        ForEach(GalleryFilter.allCases, id: \.self) { f in
                            Button {
                                filter = f
                                loadAssets()
                            } label: {
                                Text(f.rawValue)
                                    .font(.system(size: 13, weight: .semibold))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background(filter == f ? Color.white.opacity(0.26) : Color.white.opacity(0.08))
                                    .foregroundColor(.white)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)

                if authStatus == .denied || authStatus == .restricted {
                    Spacer()
                    Text("Allow Photo Library access in iOS Settings.")
                        .foregroundColor(.white.opacity(0.75))
                        .font(.system(size: 15, weight: .medium))
                    Spacer()
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(assets, id: \.localIdentifier) { asset in
                                Button {
                                    appState.openLocalMedia(asset: asset)
                                } label: {
                                    ZStack(alignment: .bottomTrailing) {
                                        if let img = thumbs[asset.localIdentifier] {
                                            Image(uiImage: img)
                                                .resizable()
                                                .aspectRatio(contentMode: .fill)
                                                .frame(height: 112)
                                                .clipped()
                                        } else {
                                            Color.white.opacity(0.08)
                                                .frame(height: 112)
                                        }

                                        if asset.mediaType == .video {
                                            Text(formatDuration(asset.duration))
                                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                                .foregroundColor(.white)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.black.opacity(0.65))
                                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                                .padding(6)
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12)
                                            .stroke(Color.white.opacity(0.14), lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                                .onAppear {
                                    requestThumb(for: asset)
                                }
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 18)
                    }
                }
            }
        }
        .onAppear {
            requestPermissionAndLoad()
        }
    }

    private func requestPermissionAndLoad() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        authStatus = status
        if status == .authorized || status == .limited {
            loadAssets()
        } else if status == .notDetermined {
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { newStatus in
                DispatchQueue.main.async {
                    self.authStatus = newStatus
                    if newStatus == .authorized || newStatus == .limited {
                        self.loadAssets()
                    }
                }
            }
        }
    }

    private func loadAssets() {
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        switch filter {
        case .all: break
        case .photos: opts.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        case .videos: opts.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        }
        let fetched = PHAsset.fetchAssets(with: opts)
        var list: [PHAsset] = []
        list.reserveCapacity(min(fetched.count, 180))
        fetched.enumerateObjects { asset, idx, stop in
            list.append(asset)
            if idx >= 179 { stop.pointee = true }
        }
        assets = list
    }

    private func requestThumb(for asset: PHAsset) {
        if thumbs[asset.localIdentifier] != nil { return }
        let opts = PHImageRequestOptions()
        opts.isNetworkAccessAllowed = true
        opts.deliveryMode = .opportunistic
        imageManager.requestImage(
            for: asset,
            targetSize: CGSize(width: 260, height: 260),
            contentMode: .aspectFill,
            options: opts
        ) { img, _ in
            if let img = img {
                DispatchQueue.main.async {
                    self.thumbs[asset.localIdentifier] = img
                }
            }
        }
    }

    private func formatDuration(_ sec: TimeInterval) -> String {
        let s = max(0, Int(sec.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}