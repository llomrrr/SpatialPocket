import SwiftUI
import Photos

struct SpatialGalleryView: View {
    enum Filter: String, CaseIterable { case all = "All", photos = "Photos", videos = "Videos" }
    @State private var filter: Filter = .all
    @State private var assets: [PHAsset] = []
    @State private var authDenied = false
    let onSelectPhoto: (String) -> Void
    let onSelectVideo: (String) -> Void

    private let cols = [GridItem(.adaptive(minimum: 138, maximum: 170), spacing: 12)]

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Gallery")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                HStack(spacing: 6) {
                    ForEach(Filter.allCases, id: \.self) { f in
                        Button(f.rawValue) {
                            filter = f; loadAssets()
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(filter == f ? Color.white.opacity(0.24) : Color.clear, in: Capsule())
                        .foregroundColor(filter == f ? .white : .white.opacity(0.68))
                    }
                }
                .padding(3)
                .background(Color.white.opacity(0.10), in: Capsule())
            }
            .padding(.horizontal, 20).padding(.top, 18)

            if authDenied {
                Spacer()
                Text("Allow Photo Library access in iPhone Settings to browse here.")
                    .foregroundColor(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .padding()
                Spacer()
            } else {
                ScrollView {
                    LazyVGrid(columns: cols, spacing: 12) {
                        ForEach(assets, id: \.localIdentifier) { asset in
                            GalleryThumbCell(asset: asset) {
                                if asset.mediaType == .video { onSelectVideo(asset.localIdentifier) }
                                else { onSelectPhoto(asset.localIdentifier) }
                            }
                        }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 20)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.72))
        .onAppear { requestAndLoad() }
    }

    private func requestAndLoad() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .authorized || status == .limited {
            loadAssets()
        } else if status == .notDetermined {
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { newStatus in
                DispatchQueue.main.async {
                    if newStatus == .authorized || newStatus == .limited { loadAssets() }
                    else { authDenied = true }
                }
            }
        } else {
            authDenied = true
        }
    }

    private func loadAssets() {
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.fetchLimit = 120
        switch filter {
        case .photos: opts.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        case .videos: opts.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        case .all: break
        }
        let fetched = PHAsset.fetchAssets(with: opts)
        var list: [PHAsset] = []
        fetched.enumerateObjects { a, _, _ in list.append(a) }
        assets = list
    }
}

private struct GalleryThumbCell: View {
    let asset: PHAsset
    let onTap: () -> Void
    @State private var img: UIImage?

    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .aspectRatio(1.15, contentMode: .fit)
                if let img = img {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                        .aspectRatio(1.15, contentMode: .fill)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                if asset.mediaType == .video {
                    Text(formatDuration(asset.duration))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Color.black.opacity(0.62), in: Capsule())
                        .padding(7)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.16), lineWidth: 0.7))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .onAppear {
            let mgr = PHImageManager.default()
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .opportunistic
            opts.isNetworkAccessAllowed = true
            mgr.requestImage(for: asset, targetSize: CGSize(width: 280, height: 240), contentMode: .aspectFill, options: opts) { image, _ in
                if let image = image { self.img = image }
            }
        }
    }

    private func formatDuration(_ sec: TimeInterval) -> String {
        let s = Int(sec.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}