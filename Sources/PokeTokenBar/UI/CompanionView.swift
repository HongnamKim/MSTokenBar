import SwiftUI

func rarityColor(_ r: Rarity?) -> Color {
    switch r {
    case .uncommon: return .green
    case .rare: return .blue
    case .legendary: return .orange
    default: return .gray
    }
}

/// 희귀도 캡슐을 늘어놓는 순서(귀한 것부터) — 포획 로그 요약 헤더와 도감 헤더가 공유한다.
/// 순수 표시 순서다. 목록 정렬에는 쓰지 않는다.
let rarityDisplayOrder: [Rarity] = [.legendary, .rare, .uncommon, .common]

/// The shop and inventory share the same tool artwork.
@MainActor
struct ItemIconView: View {
    let kind: ItemKind
    var size: CGFloat = 30

    var body: some View {
        WorkshopIcon(WorkshopArt(item: kind), size: size)
    }
}

/// SpriteView 가 그리는 주체(정적 이미지 + 그 이미지가 어느 종의 것인지)의 전이 규칙.
///
/// SwiftUI `.task` 는 호스트 없이 돌릴 수 없어 규칙만 순수 값 전이로 빼 둔다(`GIFDecoder.capFrameRate` 와 같은 방식).
/// 여기 담긴 규칙은 둘 다 "화면에 남은 픽셀이 지금 주체의 것인가"를 지킨다.
struct SpriteSubject: Equatable {
    var image: NSImage?
    /// image 가 어느 speciesID 것인지. nil = 알(또는 로드된 개체 없음).
    var loadedID: Int?
    var loadedShiny = false
    /// True when `image` was requested as the back sprite (it may still be the front one if no back exists).
    var loadedBack = false

    /// Keep the cached pixels and their identity together, including when a pending load is cancelled.
    func startingLoad(cachedImage: NSImage?, for id: Int, shiny: Bool,
                      back: Bool = false) -> SpriteSubject {
        SpriteSubject(image: cachedImage, loadedID: cachedImage == nil ? nil : id,
                      loadedShiny: shiny, loadedBack: back)
    }

    /// 주체가 알로 바뀌었다(졸업·새 알). 이전 **개체**의 이미지는 다른 주체의 픽셀이라 버린다.
    /// 이미 박스 상태면 첫 화면에 표시한 이미지를 유지한다.
    func becomingEgg(cachedEgg: NSImage?) -> SpriteSubject {
        guard loadedID != nil else { return self }
        return SpriteSubject(image: cachedEgg, loadedID: nil)
    }

    /// 로드된 정적 스프라이트를 반영한 결과. **취소된 로드는 nil — 상태를 아예 건드리지 않는다.**
    /// 취소는 곧 주체가 바뀌었다는 뜻이고, 협조적 취소라 continuation 은 그대로 실행되므로 후속 `.task`
    /// 가 이미 새 주체로 잡아 둔 상태를 뒤늦게 덮어쓸 수 있다. 그러면 알 위에 옛 개체가 되살아나고
    /// (#135 와 같은 증상), 실패한 로드가 `loadedID` 만 남기면 다음에 그 종이 다시 활성일 때
    /// "이미 로드됨"으로 판단해 박스 도트가 고정된다.
    /// (nil 로 돌려주는 이유: 같은 값을 되쓰면 @State 무효화가 한 번 더 돌아 항상 떠 있는 펫에 불필요한 재렌더가 생긴다.)
    func applyingLoad(_ image: NSImage?, for id: Int, cancelled: Bool,
                      shiny: Bool = false, back: Bool = false) -> SpriteSubject? {
        cancelled ? nil : SpriteSubject(image: image, loadedID: id, loadedShiny: shiny,
                                        loadedBack: back)
    }

}

/// Distance from a `SpriteView` box top to the sprite's visible top; emitted only on request.
struct SpriteVisibleTopKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}

/// 스프라이트 1개(런타임 로드 + 캐시). 없으면 박스 도트. bob 으로 가벼운 상하 움직임.
/// animated=true 면 Gen-V GIF 프레임을 순환(미지원/오프라인이면 정적+bob 으로 폴백).
@MainActor
struct SpriteView: View {
    let speciesID: Int?
    var size: CGFloat = 84
    var bob: Bool = false
    var animated: Bool = false
    var shiny: Bool = false
    /// GIF 프레임 지속의 하한(초). 0=원본 delay 그대로. >0 이면 fps 상한 + wakeup 코얼레싱을 적용해
    /// idle 배터리를 통제한다 — 항상 떠 있는 플로팅 펫과 메뉴바 GIF 가 **같은 규율**을 쓰게.
    /// 규율 = "캡이 존재한다(>0)"이며, 두 표면은 지금 같은 사용자 설정
    /// (`UsageStore.AnimationQuality.frameFloor`)을 읽는다. 값이 표면별로 갈릴 수는 있다 —
    /// 22px 메뉴바보다 큰 펫은 같은 fps 에서도 끊김이 더 보인다.
    /// 팝오버 등 일시적 표시는 0(기본)으로 두어 네이티브 fps 유지.
    var minFrameDelay: TimeInterval = 0
    /// Show the back sprite (the companion turned away); missing back sprites fall back to the front one.
    var back: Bool = false
    /// Emit `SpriteVisibleTopKey` so an overlay can sit on the visible sprite instead of its box.
    var reportsVisibleTop = false
    private let showsGradeBadge: Bool
    /// Flip the artwork left-right. Only the image flips; the grade badge stays readable at the bottom-right.
    var mirrored = false
    private let spriteStore: SpriteStore
    @State private var subject: SpriteSubject
    @State private var up = false
    @State private var frames: [(image: NSImage, delay: TimeInterval)] = []
    @State private var frameIndex = 0

    init(speciesID: Int?, size: CGFloat = 84, bob: Bool = false, animated: Bool = false,
         shiny: Bool = false, minFrameDelay: TimeInterval = 0, spriteStore: SpriteStore = .shared,
         back: Bool = false,
         reportsVisibleTop: Bool = false, showsGradeBadge: Bool = true, mirrored: Bool = false) {
        self.showsGradeBadge = showsGradeBadge
        self.reportsVisibleTop = reportsVisibleTop
        self.mirrored = mirrored
        self.speciesID = speciesID
        self.spriteStore = spriteStore
        self.back = back
        self.size = size
        self.bob = bob
        self.animated = animated
        self.shiny = shiny
        self.minFrameDelay = minFrameDelay
        // 캐시에 있으면 즉시(동기) 표시 — 재렌더 플래시 방지 + 정적 스냅샷에서도 보임.
        let cached = speciesID.map { SpriteLoader.cachedImage(speciesID: $0, shiny: shiny, directory: spriteStore.directory, back: back) } ?? WorkshopArt.box.image
        let cachedFrames = animated ? speciesID.map {
            SpriteLoader.cachedFrames(speciesID: $0, shiny: shiny, directory: spriteStore.directory, back: back)
        } ?? [] : []
        _frames = State(initialValue: GIFDecoder.capFrameRate(cachedFrames, floor: minFrameDelay))
        _subject = State(initialValue: SpriteSubject(image: cached,
                                                    loadedID: (speciesID != nil && cached != nil) ? speciesID : nil,
                                                    loadedShiny: shiny,
                                                    loadedBack: back))
    }

    /// GIF 프레임 로드 task 의 정체성 — 바뀌면 재디코드·재솎아내기. **하한을 포함한다**:
    /// 프레임은 하한에 맞춰 솎아낸 결과물이라, 빠지면 fps 설정 변경이 종 교체까지 안 먹는다
    /// (`AppDelegate.menuSpriteKey` 와 같은 이유). 순수·테스트용.
    static func frameTaskID(speciesID: Int?, shiny: Bool, floor: TimeInterval, animated: Bool = true,
                            back: Bool = false) -> String {
        let id = "\(speciesID.map(String.init) ?? "nil")-\(shiny)-\(floor)-\(animated)"
        return back ? id + "-back" : id
    }

    /// 디코드된 GIF 프레임 중 실제로 재생할 것 — 취소됐거나 2프레임 미만이면 빈 배열(정적 폴백).
    /// 취소 검사가 여기 있는 이유: `frames` 는 body 에서 `img` 보다 먼저 그려지므로, 취소된 로드가
    /// 뒤늦게 대입되면 새 주체(알) 위에 옛 개체의 GIF 가 정지 상태로 올라온다.
    static func framesToApply(_ decoded: [(image: NSImage, delay: TimeInterval)],
                              cancelled: Bool) -> [(image: NSImage, delay: TimeInterval)] {
        (cancelled || decoded.count < 2) ? [] : decoded
    }

    /// 전이 결과를 @State 로 되돌린다(State 세터는 nonmutating). 값이 그대로면 쓰지 않는다 —
    /// @State 는 같은 값을 써도 무효화가 돌아, 항상 떠 있는 펫에 불필요한 재렌더가 생긴다.
    private func apply(_ next: SpriteSubject) {
        guard next != subject else { return }
        subject = next
    }
    private func loadStaticImage(for id: Int) async {
        let loaded = await SpriteLoader.image(speciesID: id, animated: false, shiny: shiny, store: spriteStore, back: back)
        if let next = subject.applyingLoad(loaded, for: id, cancelled: Task.isCancelled,
                                           shiny: shiny, back: back) {
            apply(next)
        }
    }

    /// 정적 스프라이트를 다시 불러야 하는가 — 종이 바뀌었거나 **이로치 여부가 뒤집혔을 때**.
    /// 순수·테스트용(`GIFDecoder.capFrameRate` 와 같은 이유). 종만 비교하던 과거 판정은 도감의 이로치 토글에서
    /// .task 가 다시 돌아도 "이미 그 종을 로드했다"로 판정해 색이 안 바뀌는 회귀를 낳았다.
    static func needsReload(loadedID: Int?, loadedShiny: Bool, id: Int, shiny: Bool,
                            loadedBack: Bool = false, back: Bool = false) -> Bool {
        loadedID != id || loadedShiny != shiny || loadedBack != back
    }

    /// size×size 슬롯 안에서 이 이미지가 실제로 차지할 크기 — 원본 비율 유지(SpriteFit).
    /// 순수·테스트용. `.resizable()` 은 프레임을 그대로 채우므로(늘어남) 프레임을 미리 재서 넘긴다.
    /// 정사각 원본(정적 96×96·아이템 30×30)은 size×size 그대로라 기존 레이아웃과 동일하다.
    static func imageSize(for image: NSImage, box: CGFloat) -> CGSize {
        SpriteFit.size(for: image.size, box: box)
    }

    /// 비율 유지로 잰 이미지 프레임 + 바깥 size×size 슬롯. 바깥 슬롯을 유지하는 이유: 진화 라인·도감
    /// 그리드의 폭 계산(EvoLineView.rowWidth 등)이 칸을 정사각으로 전제한다 — 안쪽만 줄여야 안 흔들린다.
    @ViewBuilder
    private func fitted(_ image: NSImage) -> some View {
        let scale = speciesID.flatMap(GunplaID.decode)?.grade.displayScale ?? 1
        let fit = Self.imageSize(for: image, box: size * scale)
        Image(nsImage: image).resizable().interpolation(.none)
            .frame(width: fit.width, height: fit.height)
            .scaleEffect(x: mirrored ? -1 : 1, y: 1)
            .frame(width: size, height: size)
    }

    /// One anchor for the whole animation (see `SpriteVisibleTop.anchorFraction`), so it does not jitter per frame.
    private var visibleTop: CGFloat? {
        guard reportsVisibleTop else { return nil }
        let images = frames.isEmpty ? (subject.image.map { [$0] } ?? []) : frames.map(\.image)
        guard let first = images.first else { return nil }
        let fraction = SpriteVisibleTop.anchorFraction(of: images.map(SpriteVisibleTop.opaqueTopFraction))
        return SpriteVisibleTop.inset(box: size, imageSize: first.size, opaqueTopFraction: fraction)
    }

    var body: some View {
        Group {
            if !frames.isEmpty {
                // GIF 애니메이션 경로 — 현재 프레임만 렌더. Gen-V GIF 캔버스는 종마다 비정사각이라
                // (잭키 36×66) 정사각으로 늘리면 뚱뚱해진다 → fitted 로 비율 유지.
                fitted(frames[frameIndex % frames.count].image)
            } else if let img = subject.image {
                fitted(animated && speciesID != nil ? SpriteLoader.animationPlaceholder(img) : img)
            } else {
                WorkshopIcon(.box, size: size)
            }
        }
        // GIF 재생 중엔 bob 정지(프레임 자체가 움직임) — 폴백/정적일 때만 상하 움직임
        .offset(y: bob && frames.isEmpty && up ? -3 : 0)
        .overlay(alignment: .bottomTrailing) {
            if showsGradeBadge, size >= 24, let grade = speciesID.flatMap(GunplaID.decode)?.grade {
                GunplaGradeBadge(grade: grade, spriteSize: size)
            }
        }
        .task(id: Self.frameTaskID(speciesID: speciesID, shiny: shiny, floor: minFrameDelay,
                                  animated: animated, back: back)) {
            // animated 프레임은 id/shiny 변경 시 항상 초기화(이전 개체 프레임 잔상 방지)
            frames = animated ? GIFDecoder.capFrameRate(
                speciesID.map { SpriteLoader.cachedFrames(speciesID: $0, shiny: shiny, directory: spriteStore.directory, back: back) } ?? [],
                floor: minFrameDelay) : []
            frameIndex = 0
            guard let id = speciesID else {
                apply(subject.becomingEgg(cachedEgg: WorkshopArt.box.image))
                return
            }
            // Drop the previous sprite before any await; cached pixels and metadata change atomically.
            let reloadNeeded = Self.needsReload(loadedID: subject.loadedID, loadedShiny: subject.loadedShiny,
                                                id: id, shiny: shiny, loadedBack: subject.loadedBack, back: back)
            if reloadNeeded {
                let cached = SpriteLoader.cachedImage(speciesID: id, shiny: shiny, directory: spriteStore.directory, back: back)
                apply(subject.startingLoad(cachedImage: cached, for: id, shiny: shiny, back: back))
            }
            // Request animation before a missing static PNG can hold playback behind a network fetch.
            if animated && frames.isEmpty {
                let decoded = await SpriteLoader.recoveringAnimationFrames(
                    speciesID: id, shiny: shiny, store: spriteStore, back: back,
                    onUnavailable: { await loadStaticImage(for: id) })
                guard !Task.isCancelled else { return }
                frames = GIFDecoder.capFrameRate(Self.framesToApply(decoded, cancelled: false), floor: minFrameDelay)
            } else if frames.isEmpty {
                // Nonanimated views still fetch the exact PNG variant once.
                await loadStaticImage(for: id)
            }
            guard !frames.isEmpty, !Task.isCancelled else { return }
            // delay 기반 프레임 advance. .task 취소 시(speciesID 변경/뷰 소멸) 루프 종료 — 누수 없음
            while !Task.isCancelled {
                let delay = frames[frameIndex % frames.count].delay
                // minFrameDelay>0(플로팅 펫): tolerance 로 wakeup 코얼레싱 — 메뉴바 `Timer.tolerance`
                // 와 같은 규율(항상 뜬 표면의 idle 배터리 통제). 0 이면 코얼레싱 없이 네이티브.
                // 코얼레싱 배수는 메뉴바와 공유한다 — 늦게만 발화하므로 크게 두면 재생이 늘어진다
                // (`AppDelegate.menuFrameTolerance` 주석).
                try? await Task.sleep(
                    for: .seconds(delay),
                    tolerance: minFrameDelay > 0 ? .seconds(delay * AppDelegate.menuFrameTolerance) : .zero)
                if Task.isCancelled { break }
                frameIndex = (frameIndex + 1) % frames.count
            }
        }
        .onAppear {
            guard bob else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { up = true }
        }
        .preference(key: SpriteVisibleTopKey.self, value: visibleTop)
    }
}

/// 진화 라인(초기→최종, 다음 후보 미리보기). done/cur/future.
///
/// 분기 라인은 "현재 경로 + 다음 후보 전부"라 길다(이브이 = 본체 1 + 후보 8 → 40pt 기준 472pt).
/// 폭 제한 없는 HStack 은 팝오버 콘텐츠 폭(332pt)을 넘고, **넘친 자식이 부모 VStack 폭을 부풀려
/// 팝오버 전체가 좌우로 잘린다**(진화줄뿐 아니라 탭바·합계까지). `maxWidth` 를 주면 그 폭 안에서
/// 가로 스크롤한다 — 썸네일 크기는 유지하고, 가장자리 페이드 + 셰브론으로 스크롤 가능함을 알린다.
@MainActor
struct EvoLineView: View {
    let nodes: [EvoLineItem]
    let mysteryLabel: String
    var language: AppLanguage = .systemDefault
    var thumb: CGFloat = 40
    var shiny: Bool = false     // 개체가 shiny 면 라인 전체를 shiny 스프라이트로
    var names: [Int: String]? = nil   // 제공되면 각 스프라이트 밑에 작은 이름 라벨(도감 단계별 이름)
    /// 한 줄이 쓸 수 있는 가로 폭. 기본 .infinity = 제한 없음(스크롤 없이 나열).
    var maxWidth: CGFloat = .infinity
    var nameFontSize: CGFloat = 8
    var nameLineLimit: Int = 1
    var nameMinimumScaleFactor: CGFloat = 0.7
    /// Species number → dex `collectionID` (`CompanionStore.dexLinkTargets`). Together with
    /// `onOpenDexEntry` it makes the sprites of species in the dex open their Pokédex page.
    var dexLinks: [Int: String] = [:]
    var onOpenDexEntry: ((String) -> Void)? = nil
    /// Injectable so render tests stay offline and away from the real sprite cache.
    var spriteStore: SpriteStore = .shared

    private static let spacing: CGFloat = 2
    /// 화살표 칸 폭 = 썸네일 × 이 비율. 고정 frame 을 줘 SF Symbol 글리프 폭에 의존하지 않게 한다 —
    /// rowWidth 가 실제 렌더 폭과 어긋나면 스크롤 판정이 틀어진다.
    private static let arrowRatio: CGFloat = 0.25
    /// 이름 라벨이 썸네일보다 넓어질 수 있는 최대치.
    private static let nameSlack: CGFloat = 6
    private static let fadeWidth: CGFloat = 24

    @State private var scrollX: CGFloat = 0        // 현재 가로 스크롤 오프셋
    @State private var contentWidth: CGFloat = 0   // 실제 렌더된 한 줄 폭(측정값)

    /// 한 줄이 차지하는 가로 폭. 레이아웃과 같은 식을 쓰는 순수 함수 — 이름 라벨은 상한만 알 수
    /// 있어(`.frame(maxWidth:)`) names 가 있으면 실제 폭이 이 값 이하일 수 있다.
    static func rowWidth(count: Int, thumb: CGFloat, hasNames: Bool) -> CGFloat {
        guard count > 0 else { return 0 }
        let column = thumb + (hasNames ? nameSlack : 0)
        let arrows = CGFloat(count - 1) * thumb * arrowRatio
        // 아이템 수 = 썸네일 count + 화살표 (count-1) → 사이 간격은 (2*count - 2)개
        let gaps = CGFloat(2 * count - 2) * spacing
        return CGFloat(count) * column + arrows + gaps
    }

    /// 스크롤 컨테이너가 필요한가 — 한 줄이 `maxWidth` 를 넘는가. 순수 함수(오버플로 회귀 테스트 대상).
    /// 안 넘으면 기존과 완전히 동일한 평범한 HStack 을 그린다(대부분의 2~3단계 라인).
    static func needsScroll(count: Int, thumb: CGFloat, hasNames: Bool, maxWidth: CGFloat) -> Bool {
        guard maxWidth.isFinite, maxWidth > 0 else { return false }
        return rowWidth(count: count, thumb: thumb, hasNames: hasNames) > maxWidth
    }

    var body: some View {
        if Self.needsScroll(count: nodes.count, thumb: thumb,
                            hasNames: names != nil, maxWidth: maxWidth) {
            scrollableRow
        } else {
            row
        }
    }

    // MARK: 스크롤 라인 + 스크롤 가능 신호

    /// 어느 쪽에 스크롤 여지가 남았는지 — 페이드와 셰브론이 공유하는 순수 판정.
    /// 남은 쪽에만 띄워야 끝에 도달한 뒤 "눌러도 안 움직이는 셰브론"이 남지 않는다.
    static func scrollAffordance(scrollX: CGFloat, contentWidth: CGFloat,
                                 maxWidth: CGFloat) -> (back: Bool, forward: Bool) {
        guard contentWidth > maxWidth + 0.5 else { return (false, false) }
        return (scrollX > 0.5, scrollX < contentWidth - maxWidth - 0.5)
    }

    /// 페이드/셰브론 판정에 쓸 한 줄 폭. 측정 전(첫 프레임)엔 rowWidth 추정치를 쓴다 — 측정값만
    /// 믿으면 팝오버를 연 직후 한 프레임 동안 "스크롤 가능" 신호가 없어 그냥 잘린 것처럼 보인다.
    private var effectiveContentWidth: CGFloat {
        contentWidth > 0 ? contentWidth
                         : Self.rowWidth(count: nodes.count, thumb: thumb, hasNames: names != nil)
    }
    private var canScrollBack: Bool {
        Self.scrollAffordance(scrollX: scrollX, contentWidth: effectiveContentWidth,
                              maxWidth: maxWidth).back
    }
    private var canScrollForward: Bool {
        Self.scrollAffordance(scrollX: scrollX, contentWidth: effectiveContentWidth,
                              maxWidth: maxWidth).forward
    }

    private var scrollableRow: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                row
                    .background(
                        GeometryReader { geo in
                            let frame = geo.frame(in: .named(Self.scrollSpace))
                            Color.clear
                                .onChange(of: frame.minX, initial: true) { _, minX in scrollX = -minX }
                                .onChange(of: frame.width, initial: true) { _, w in contentWidth = w }
                        }
                    )
            }
            // 페이드+셰브론이 같은 역할을 하고, "스크롤 막대 항상 표시" 설정에선 두꺼운 legacy
            // 스크롤러가 줄 높이까지 먹는다. `.hidden` 은 그 경우를 못 막아 `.never` 여야 한다.
            .scrollIndicators(.never)
            .coordinateSpace(name: Self.scrollSpace)
            .frame(maxWidth: maxWidth, alignment: .leading)
            // 넘치는 쪽 가장자리를 흐리게 — 잘린 게 아니라 "이어진다"는 표시.
            .mask(edgeFade)
            .overlay(alignment: .topLeading) { chevron(forward: false, proxy: proxy) }
            .overlay(alignment: .topTrailing) { chevron(forward: true, proxy: proxy) }
            .animation(.easeInOut(duration: 0.15), value: canScrollBack)
            .animation(.easeInOut(duration: 0.15), value: canScrollForward)
        }
    }

    private static let scrollSpace = "evoLineScroll"

    /// 스크롤 여지가 있는 쪽만 페이드아웃하는 마스크(가운데는 불투명).
    private var edgeFade: some View {
        let f = Self.fadeWidth / maxWidth   // 이 경로는 needsScroll 통과 = maxWidth 유한·양수
        return LinearGradient(
            stops: [
                .init(color: canScrollBack ? .clear : .black, location: 0),
                .init(color: .black, location: f),
                .init(color: .black, location: 1 - f),
                .init(color: canScrollForward ? .clear : .black, location: 1),
            ],
            startPoint: .leading, endPoint: .trailing)
    }

    /// 한 화면씩 넘기는 셰브론. 스크롤 여지가 있는 쪽에만 떠서 신호를 겸한다
    /// (스크롤바를 껐으므로 이게 유일한 시각 단서이자 마우스 사용자의 조작 수단).
    @ViewBuilder
    private func chevron(forward: Bool, proxy: ScrollViewProxy) -> some View {
        if forward ? canScrollForward : canScrollBack {
            Button {
                withAnimation(.easeInOut(duration: 0.25)) {
                    // 앵커는 항상 .leading — 콘텐츠 끝을 넘는 요청이 clamp 되어 끝에 정확히 닿는다.
                    // .trailing 은 마지막 칸에서 끝에 못 미쳐 멈췄다(실측).
                    proxy.scrollTo(pageTarget(forward: forward), anchor: .leading)
                }
            } label: {
                Image(systemName: forward ? "chevron.right" : "chevron.left")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .background(.regularMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(forward ? L(language).evolutionScrollNext : L(language).evolutionScrollPrevious)
            .padding(forward ? .trailing : .leading, 1)
            .padding(.top, max(0, thumb / 2 - 8))   // 16pt 버튼의 중심을 스프라이트 중심에
            .transition(.opacity)
        }
    }

    private func pageTarget(forward: Bool) -> Int {
        Self.pageTarget(forward: forward, scrollX: scrollX, count: nodes.count,
                        thumb: thumb, hasNames: names != nil, maxWidth: maxWidth)
    }

    /// 셰브론 한 번에 이동할 칸 인덱스 — 왼쪽 끝 칸에서 "한 화면에 보이는 칸 수"만큼 앞/뒤로.
    /// 현재 위치 기준이라 누를 때마다 목표가 바뀐다(고정 목표는 재클릭 시 제자리 — 겪은 회귀).
    static func pageTarget(forward: Bool, scrollX: CGFloat, count: Int,
                           thumb: CGFloat, hasNames: Bool, maxWidth: CGFloat) -> Int {
        guard count > 0 else { return 0 }
        let stride = thumb + (hasNames ? nameSlack : 0) + thumb * arrowRatio + spacing * 2
        let visible = max(1, Int(maxWidth / stride))
        let first = max(0, Int((scrollX / stride).rounded()))
        return min(max(0, first + (forward ? visible : -visible)), count - 1)
    }

    // MARK: 라인 본체

    /// Which dex page a node opens. Only species already in the dex link — the `?` placeholder and
    /// uncaught species have no page. Pure function (regression-tested).
    static func dexLinkTarget(for node: EvoLineItem, links: [Int: String]) -> String? {
        guard case .species(let id) = node.content else { return nil }
        return links[id]
    }

    private func dexLinkModifier(for node: EvoLineItem) -> DexEntryLink {
        let target = onOpenDexEntry == nil ? nil : Self.dexLinkTarget(for: node, links: dexLinks)
        var name: String?
        if case .species(let id) = node.content, let names, let raw = names[id] {
            name = raw
        }
        return DexEntryLink(target: target, hint: L(language).dexOpenEntryHint,
                            accessibilityName: name, cornerRadius: 6, open: onOpenDexEntry)
    }

    private var row: some View {
        HStack(alignment: .top, spacing: Self.spacing) {
            ForEach(Array(nodes.enumerated()), id: \.offset) { i, node in
                if i > 0 {
                    Image(systemName: "arrow.right").font(.system(size: thumb * 0.2))
                        .foregroundStyle(.tertiary)
                        .frame(width: thumb * Self.arrowRatio)
                        .padding(.top, thumb * 0.4)   // 스프라이트 세로 중앙에 정렬
                }
                VStack(spacing: 1) {
                    Group {
                        switch node.content {
                        case .species(let id):
                            SpriteView(speciesID: id, size: thumb, shiny: shiny, spriteStore: spriteStore)
                        case .mystery:
                            Text("?")
                                .font(.system(size: thumb * 0.55, weight: .bold, design: .rounded))
                                .frame(width: thumb, height: thumb)
                                .accessibilityLabel(Text(mysteryLabel))
                        }
                    }
                        .opacity(node.state == .future ? 0.32 : 1)
                        .saturation(node.state == .future ? 0.4 : 1)
                        .overlay(alignment: .bottom) {
                            if node.state == .current {
                                Circle().fill(Color.accentColor).frame(width: 4, height: 4).offset(y: 2)
                            }
                        }
                    if let names, case .species(let id) = node.content {
                        Text(names[id] ?? "…")
                            .font(.system(size: nameFontSize)).foregroundStyle(.secondary)
                            .lineLimit(nameLineLimit).minimumScaleFactor(nameMinimumScaleFactor)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: thumb + Self.nameSlack)
                    }
                }
                .frame(width: thumb + (names == nil ? 0 : Self.nameSlack))
                // After the fixed frame, so the link only adds a hover background — column widths
                // (and `rowWidth`) stay exactly as measured.
                .modifier(dexLinkModifier(for: node))
                .id(i)   // 셰브론 페이징(ScrollViewProxy.scrollTo) 대상
            }
        }
    }
}

/// Growth bar. Hovering 300 ms grows it with a small spring "plop" and reveals the exact numbers
/// ("X / Y · Z%") inside; leaving shrinks it back. The expanded height is always reserved, so the
/// hover never moves the layout or resizes the popover.
@MainActor
struct LabeledProgressBar: View {
    let value: Double
    let label: String
    @State private var expanded = false
    @State private var hoverTask: Task<Void, Never>?

    private static let collapsedHeight: CGFloat = 6
    private static let expandedHeight: CGFloat = 12

    var body: some View {
        Capsule().fill(Color.secondary.opacity(0.2))
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule().fill(Color.orange).frame(width: geo.size.width * min(1, max(0, value)))
                }
            }
            .overlay {
                Text(label)
                    .font(.system(size: 9, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 6)
                    .opacity(expanded ? 1 : 0)
                    // In after the bar has grown; out at once so it never squeezes into the thin bar.
                    .animation(expanded ? .easeIn(duration: 0.12).delay(0.12) : .easeOut(duration: 0.06),
                               value: expanded)
            }
            .clipShape(Capsule())
            .frame(height: expanded ? Self.expandedHeight : Self.collapsedHeight)
            .frame(height: Self.expandedHeight)
            .contentShape(Rectangle())
            .onHover { hovering in
                hoverTask?.cancel()
                if hovering {
                    hoverTask = Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled else { return }
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) { expanded = true }
                    }
                } else {
                    withAnimation(.easeOut(duration: 0.18)) { expanded = false }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityValue(label)
    }
}

/// Makes a sprite open its Pokédex detail page. With no target (egg, uncaught species, `?` node)
/// the content is returned untouched — no button, hover highlight or tooltip — so only real links
/// look clickable. The hover highlight is a background, so it never changes the sprite's layout.
@MainActor
struct DexEntryLink: ViewModifier {
    let target: String?
    let hint: String
    let accessibilityName: String?
    let cornerRadius: CGFloat
    let open: ((String) -> Void)?
    @State private var isHovered = false

    func body(content: Content) -> some View {
        if let target, let open {
            Button { open(target) } label: {
                content
                    .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
                    .background {
                        if isHovered {
                            RoundedRectangle(cornerRadius: cornerRadius).fill(Color.primary.opacity(0.1))
                        }
                    }
                    .animation(.easeOut(duration: 0.12), value: isHovered)
            }
            .buttonStyle(.plain)
            .onContinuousHover { phase in
                isHovered = phase != .ended
                Self.cursor(after: phase == .ended ? .ended : .moved, wasHovered: isHovered)?.nsCursor.set()
            }
            // A click navigates the link away while the pointer is still on it; no `.ended` follows,
            // so without this the hand cursor sticks on the next screen.
            .onDisappear { Self.cursor(after: .disappeared, wasHovered: isHovered)?.nsCursor.set() }
            .help(hint)
            .accessibilityLabel(accessibilityName.map { "\($0), \(hint)" } ?? hint)
        } else {
            content
        }
    }
}

extension DexEntryLink {
    enum HoverEvent { case moved, ended, disappeared }
    enum Cursor {
        case hand, arrow
        var nsCursor: NSCursor { self == .hand ? .pointingHand : .arrow }
    }

    /// The cursor to set after a hover event, or nil to leave it alone. `set()` (not push/pop) so
    /// nothing can stay stacked; disappearing only resets a cursor this link set itself.
    static func cursor(after event: HoverEvent, wasHovered: Bool) -> Cursor? {
        switch event {
        case .moved: .hand
        case .ended: .arrow
        case .disappeared: wasHovered ? .arrow : nil
        }
    }
}

/// "예약 · {name} · 이번 박스 25% (2/4)" — one line; only the name truncates.
@MainActor
struct PreorderStatusLine: View {
    let l: L
    let name: String
    let preorder: Preorder
    let nextBox: Bool

    private var trailing: String {
        preorder.isGuaranteedNext
            ? l.preorderStatusGuaranteed(nextBox: nextBox)
            : l.preorderStatusOdds(box: preorder.boxNumber, nextBox: nextBox)
    }

    var body: some View {
        HStack(spacing: 4) {
            WorkshopIcon(.box, size: 11)
            Text("\(l.preorderShort) ·").fixedSize()
            Text(name).lineLimit(1).truncationMode(.tail)
            Text("· \(trailing)").fixedSize()
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}

/// 팝오버 상단 — 현재 포켓몬 + 진화 진행 + 부화/진화 연출.
@MainActor
struct CompanionHeader: View {
    let store: CompanionStore
    /// Opens a species' Pokédex detail page (`PopoverNavigation.openDexEntry`). nil = sprites inert.
    var onOpenDexEntry: ((String) -> Void)? = nil
    /// Injectable so render tests stay offline and away from the real sprite cache.
    var spriteStore: SpriteStore = .shared
    // 연출 상태 — 부화/진화 순간 흰 플래시 + 스프링 스케일(본가 진화 신 오마주)
    @State private var flashOpacity: Double = 0
    @State private var celebScale: CGFloat = 1
    @State private var shinyBurst = false
    @State private var seenSeq = -1     // 재생 완료한 celebrationSeq (팝오버 재오픈 시 1회 재생 보장)
    @State private var eggWiggle = false
    // 사탕 "+XP" 순간 표시 (진화 없이 부분 진행일 때도 피드백)
    @State private var seenCandySeq = -1
    @State private var candyXPShown = false
    @State private var candyXPAmount = 0     // 표시 순간 캡처(consume 후에도 텍스트 유지)

    /// Hover tooltip for the growth bars: "X / Y · Z%". Used is clamped to total (egg usage can
    /// overshoot while a hatch retry is pending) and the percent floors, so 100% means done.
    nonisolated static func progressDetail(used: Int, total: Int) -> String {
        let used = min(used, total)
        let percent = total > 0 ? used * 100 / total : 0
        return "\(TokenFormatter.compact(used)) / \(TokenFormatter.compact(total)) · \(percent)%"
    }

    /// 부화 임박(90%+) — 알이 흔들리고 문구가 바뀐다.
    private var eggImminent: Bool { store.isEgg && store.eggProgress >= 0.9 }

    var body: some View {
        // Computed once per render and shared by the big sprite and the evolution line.
        let dexLinks = onOpenDexEntry == nil ? [:] : store.dexLinkTargets
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                SpriteView(speciesID: store.currentSpeciesID, size: 76, bob: true, animated: true,
                           shiny: store.currentIsShiny, spriteStore: spriteStore,
                           back: store.facesBack)
                    .frame(width: 76, height: 76)
                    .background(Color.secondary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .rotationEffect(.degrees(eggImminent && eggWiggle ? 5 : (eggImminent ? -5 : 0)))
                    .scaleEffect(celebScale)
                    .overlay(RoundedRectangle(cornerRadius: 12).fill(.white).opacity(flashOpacity))
                    .overlay(alignment: .topTrailing) {
                        if shinyBurst {
                            WorkshopIcon(.customMark, size: 22)
                                .transition(.scale.combined(with: .opacity))
                                .offset(x: 6, y: -6)
                        }
                    }
                    .overlay(alignment: .top) {
                        if candyXPShown {
                            Text("+\(TokenFormatter.compact(candyXPAmount)) XP")
                                .font(.caption.weight(.bold)).foregroundStyle(.orange)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.regularMaterial, in: Capsule())
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                                .offset(y: -16)
                        }
                    }
                    // Outermost, so the celebration overlays and animations above stay intact.
                    // An egg has no species (nil) and therefore no link.
                    .modifier(DexEntryLink(
                        target: store.currentSpeciesID.flatMap { dexLinks[$0] },
                        hint: store.l.dexOpenEntryHint, accessibilityName: store.displayName,
                        cornerRadius: 12, open: onOpenDexEntry))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(store.displayName).font(.callout.weight(.semibold))
                        if store.currentIsShiny { WorkshopIcon(.customMark, size: 11, label: store.l.dexShinyLabel) }
                        if let r = store.rarity {
                            Badge(store.l.rarityLabel(r).uppercased(), tint: .rarity(r))
                        }
                    }
                    if let series = store.currentSeriesName {
                        Text(series).font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if store.hasActive {
                        HStack(spacing: 5) {
                            Text(store.stageText).font(.caption2).foregroundStyle(.secondary)
                            if let multiplier = store.growthMultiplier {
                                Badge(store.l.growthBoost(multiplier), tint: .orange, style: .tinted)
                                    .fixedSize()
                            }
                        }
                        LabeledProgressBar(value: store.progress,
                                           label: Self.progressDetail(used: store.state.active?.usedAtStage ?? 0,
                                                                      total: store.threshold))
                        if store.tokensToNext > 0 {
                            let amount = TokenFormatter.compact(store.tokensToNext)
                            Text(store.isFinalStage ? store.l.toGraduation(amount) : store.l.toNextEvolution(amount))
                                .font(.caption2).foregroundStyle(.tertiary)
                        }
                    } else {
                        // 알 인큐베이션 — 부화까지 진행 (임박 시 문구·색 전환)
                        HStack(spacing: 6) {
                            if !eggImminent { WorkshopIcon(.box, size: 13) }
                            Text(eggImminent ? store.l.eggImminent : store.l.eggIncubating)
                                .font(.caption2)
                                .foregroundStyle(eggImminent ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                            // 등급 보증 알이면 무엇을 품고 있는지 — 도감 칩과 같은 라벨·색.
                            // 알 스프라이트는 한 장뿐이라 등급 구분은 이 배지가 유일한 신호다.
                            if let series = store.eggSeriesID {
                                Badge(store.l.seriesBoxHint(store.seriesName(series)), tint: .accent, style: .tinted)
                                    .lineLimit(1)
                                    .layoutPriority(-1)
                            }
                            if let guarantee = store.eggGuarantee {
                                Badge(store.l.eggGuaranteeHint(guarantee), tint: .rarity(guarantee))
                            }
                        }
                        LabeledProgressBar(value: store.eggProgress,
                                           label: Self.progressDetail(used: store.state.eggUsage,
                                                                      total: store.eggHatchThreshold))
                        if store.isEgg, store.isHatchRetryDelayed {
                            HStack(alignment: .top, spacing: 4) {
                                WorkshopIcon(.hourglass, size: 12)
                                Text(store.l.eggHatchDelayed)
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        } else {
                            Text(store.l.eggToHatch(TokenFormatter.compact(store.eggTokensToHatch)))
                                .font(.caption2).foregroundStyle(.tertiary)
                        }
                        // 첫 실행(적립 0) — 정적 알 앞에서 "고장났나" 오해 방지용 한 줄 안내
                        if !store.eggStarted {
                            Text(store.l.eggFirstRunHint(TokenFormatter.compact(store.eggHatchThreshold)))
                                .font(.caption2).foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Text(statusLine).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
            }
            if let preorder = store.state.preorder {
                PreorderStatusLine(l: store.l, name: store.machineName(preorder.machineID),
                                   preorder: preorder, nextBox: store.hasActive)
            }
            if store.hasActive, !store.lineNodes.isEmpty {
                // 폭을 안 주면 분기 라인(이브이)이 넘쳐 팝오버 콘텐츠 전체가 좌우로 잘린다.
                EvoLineView(nodes: store.lineNodes, mysteryLabel: store.l.unknownNextEvolution,
                            language: store.language, shiny: store.currentIsShiny,
                            maxWidth: PopoverMetrics.scrollContentWidth,
                            dexLinks: dexLinks, onOpenDexEntry: onOpenDexEntry, spriteStore: spriteStore)
            }
            if let g = store.justGraduated {
                Text(store.l.graduated(g))
                    .font(.caption2).foregroundStyle(.orange)
            }
        }
        .onAppear {
            playCelebrationIfNeeded()
            showCandyXPIfNeeded()
            syncEggWiggle()
        }
        .onChange(of: store.celebrationSeq) { playCelebrationIfNeeded() }
        .onChange(of: store.candyFeedbackSeq) { showCandyXPIfNeeded() }
        .onChange(of: eggImminent) { syncEggWiggle() }
    }

    /// 부화/진화 연출 1회 재생 — 흰 플래시 페이드아웃 + 스프링 팝. shiny 부화는 전용기 도트 추가.
    private func playCelebrationIfNeeded() {
        guard let c = store.celebration, store.celebrationSeq != seenSeq else { return }
        seenSeq = store.celebrationSeq
        store.consumeCelebration()
        flashOpacity = 0.85
        celebScale = 0.6
        withAnimation(.easeOut(duration: 0.8)) { flashOpacity = 0 }
        withAnimation(.spring(response: 0.5, dampingFraction: 0.55)) { celebScale = 1 }
        if case .hatch(shiny: true) = c {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.5).delay(0.3)) { shinyBurst = true }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_600_000_000)
                withAnimation(.easeOut(duration: 0.5)) { shinyBurst = false }
            }
        }
    }

    /// 사탕 사용 "+XP" 1회 표시. store 를 consume 해 1회성 보장 — 다른 탭 갔다 홈 재진입해
    /// CompanionHeader 가 재마운트(@State 초기화)돼도 다시 뜨지 않는다(회귀 수정).
    private func showCandyXPIfNeeded() {
        guard store.candyFeedbackAmount > 0, store.candyFeedbackSeq != seenCandySeq else { return }
        seenCandySeq = store.candyFeedbackSeq
        candyXPAmount = store.candyFeedbackAmount
        store.consumeCandyFeedback()
        withAnimation(.spring(response: 0.4, dampingFraction: 0.6)) { candyXPShown = true }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            withAnimation(.easeOut(duration: 0.4)) { candyXPShown = false }
        }
    }

    private func syncEggWiggle() {
        if eggImminent {
            withAnimation(.easeInOut(duration: 0.35).repeatForever(autoreverses: true)) { eggWiggle = true }
        } else {
            withAnimation(.default) { eggWiggle = false }
        }
    }

    private var statusLine: String {
        let l = store.l
        switch store.displayState {
        case .egg:     return l.statusEgg
        case .idle:    return l.statusIdle
        case .working: return l.statusWorking
        case .focus:   return l.statusFocus
        case .tired:   return l.statusTired
        case .sleep:   return l.statusSleep
        case .sulk:    return l.statusSulk
        case .levelUp: return store.justEvolvedTo.map { l.statusEvolved($0) } ?? l.statusGrew
        }
    }
}

/// 희귀도 1종 캡슐 — 색 점 + 라벨 + 개수. 선택 시 원색 링 + 체크마크로 강조.
/// (solid 채움 대신 링+체크 — green/orange 위 흰 텍스트 대비 문제 회피 + 라이트/다크 양쪽 가독.
///  텍스트는 .primary 라 모드 자동 적응, 색 정체성은 점·링·체크로 유지 → 엔트리 배지와 안 어긋남.)
/// 0이면 흐리게(필터 불가).
@MainActor
struct RarityTally: View {
    let label: String
    let count: Int
    let color: Color
    var isSelected: Bool = false      // 이 희귀도로 필터 활성 → 원색 링 + 체크
    var body: some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(.system(size: 11, weight: isSelected ? .semibold : .medium))
            Text("\(count)").font(.system(size: 11, weight: .bold))
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold)).foregroundStyle(color)
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(color.opacity(isSelected ? 0.22 : 0.12))
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(isSelected ? color : color.opacity(0.35),
                                        lineWidth: isSelected ? 1.5 : 0.5))
        .opacity(count == 0 ? 0.4 : 1)
    }
}

/// 작품 목록 — 격납고 격자 대신 열리는 세로 목록. "전체" + 카탈로그 작품 순서이고, 줄을 누르면 그 작품만 보여준다.
/// 줄마다 만든 기체 수("3/13", 일반 기체)와 그 기준의 막대, 숫자 왼쪽에 메달 기준인 등급 수("등급 10/42").
/// 일반 기체를 전 등급으로 모으면 작품 메달, 전용기를 그렇게 모으면 전용기 메달.
/// 보여줄 칸이 없는 작품은 비활성. 시트·팝오버가 아니라 화면 전환이다 — `ShopView` 주석 참고.
@MainActor
struct HangarSeriesListView: View {
    let store: CompanionStore
    let selectedSeries: String?
    /// nil = the "All" row, which clears the series filter.
    let onSelect: (String?) -> Void
    let onBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(action: onBack) {
                    Label(store.l.back, systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                Spacer()
                Text(store.l.hangarSeriesLabel).font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 2) {
                    row(store.l.hangarSeriesAll, completion: nil)
                    ForEach(store.dexCompletions) { completion in
                        row(store.seriesName(completion.seriesID), completion: completion)
                            .disabled(!completion.hasHangarCells)
                            .opacity(completion.hasHangarCells ? 1 : 0.5)
                    }
                }
                .reservesScrollerLane()
            }
        }
    }

    private func row(_ name: String, completion: SeriesCompletion?) -> some View {
        let isSelected = selectedSeries == completion?.seriesID
        return Button { onSelect(completion?.seriesID) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text(name).font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1).minimumScaleFactor(0.85)
                        if completion?.isComplete == true { WorkshopIcon(.seriesMedal, size: 12) }
                        if completion?.isVariantComplete == true { WorkshopIcon(.customMedal, size: 12) }
                        Spacer(minLength: 4)
                        if let completion {
                            Text(store.l.hangarSeriesGrades(completion.ownedCells, of: completion.totalCells))
                                .font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
                                .fixedSize().padding(.trailing, 4)
                            Text("\(completion.builtMachines)/\(completion.totalMachines)")
                                .font(.system(size: 11, weight: .bold)).monospacedDigit()
                                .foregroundStyle(completion.isComplete ? Color.green : Color.secondary)
                                .fixedSize()
                        }
                    }
                    if let completion { progressBar(completion) }
                }
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold)).foregroundStyle(Color.accentColor)
                    .opacity(isSelected ? 1 : 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func progressBar(_ completion: SeriesCompletion) -> some View {
        // A series of only 전용기 has no base machines to count.
        let fraction = completion.totalMachines > 0
            ? Double(completion.builtMachines) / Double(completion.totalMachines) : 0
        return Capsule().fill(Color.secondary.opacity(0.2))
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule().fill(completion.isComplete ? Color.green : Color.accentColor)
                        .frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 4)
            .accessibilityHidden(true)
    }
}

/// 헤더의 완성 메달 — 격납고 전체·전용기 전체 등 획득한 배지를 도트 메달로 보여준다(순수 장식).
@MainActor
struct DexBadgeMedal: View {
    let art: WorkshopArt
    let help: String
    var body: some View {
        WorkshopIcon(art, size: 14, label: help)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(Color.yellow.opacity(0.14))
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Color.yellow.opacity(0.5), lineWidth: 0.5))
            .help(help)
    }
}

/// 포획 로그 요약 헤더 — 총 개체 수 + 희귀도별 개체 수 캡슐.
/// 개수 단위가 개체(store.dexCount)라 종 단위인 도감 헤더와 공유하지 않는다.
@MainActor
struct DexSummaryHeader: View {
    let store: CompanionStore
    let selected: Rarity?                  // nil = 필터 없음(전체)
    let onSelect: (Rarity) -> Void         // 캡슐 탭 → 토글
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(store.l.catchLogTitle).font(.callout.weight(.semibold))
                Text(store.l.dexTotal(store.dexEntries.count))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(rarityDisplayOrder, id: \.self) { r in
                        let count = store.dexCount(r)
                        Button { onSelect(r) } label: {
                            RarityTally(
                                label: store.l.rarityLabel(r), count: count, color: rarityColor(r),
                                isSelected: selected == r)
                        }
                        .buttonStyle(.plain)
                        .disabled(count == 0)          // 0마리 희귀도는 필터 불가
                        .help(store.l.dexFilterHint)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 컬렉션 탭 — 도감과 포획 로그를 하위 세그먼트로 전환한다.
///
/// 두 화면은 같은 데이터를 다른 축으로 본다:
///  - **격납고**: 기체 1개 = 1칸. 칸 안에 출시 등급을 늘어놓고, 등급별 모습은 상세 화면에서 본다.
///  - **로그**: 개체 1마리 = 1행. 같은 라인이 여러 행으로 나오는 게 정상 — 성격·획득 시각처럼
///    개체에 딸린 정보는 여기에만 있다.
/// 상위 탭(PopoverTab)은 그대로 4개 — 세그먼트 폭(332/2)이 넉넉해 탭바를 늘릴 필요가 없다.
@MainActor
struct CollectionView: View {
    let store: CompanionStore
    let navigation: PopoverNavigation
    var providerNames: [String: String] = [:]
    @State private var selectedRarity: Rarity?
    @State private var selectedSeries: String?
    /// The series list is open in place of the grid. Like the detail page it replaces the whole content.
    @State private var showingSeriesList = false
    @State private var searchText = ""
    @State private var shinyOnly = false
    @State private var dexSort: CompanionStore.DexSortOption = .numberAsc
    @State private var logSort: CompanionStore.CatchLogSortOption = .recentFirst
    /// The species whose detail page was just closed. The detail page replaces the grid, so Back
    /// rebuilds it; this makes it reopen on that species' page instead of page 1. Used once, and set
    /// only when Back lands on the grid: the grid's appearance is what clears it.
    /// The series list replaces the grid too, so opening it sets a machine of the page it was opened from.
    @State private var dexReturnAnchor: String?
    /// Same for the catch log: the row (`DexEntry.id`) that opened the detail page, scrolled back
    /// into view when Back rebuilds the log. Used once.
    @State private var logReturnAnchor: String?
    /// The pre-order pick's bottom panel: the tapped cell's modes, or the machine to confirm. nil = no panel.
    @State private var preorderChoice: PreorderChoice?

    /// 도감·로그 공통 높이 — 상점·가방과 같은 520. 세그먼트를 전환할 때도, 탭을 넘나들 때도
    /// 팝오버가 리사이즈되지 않는다.
    private static let contentHeight: CGFloat = 520

    private var visibleEntries: [DexEntry] {
        store.filteredDexEntries(
            query: searchText,
            rarity: selectedRarity,
            shinyOnly: shinyOnly,
            sort: logSort
        )
    }

    private var isCustomSortActive: Bool {
        navigation.showingCollectionLog ? logSort != .recentFirst : dexSort != .numberAsc
    }

    private func resetFilters() {
        searchText = ""
        shinyOnly = false
        selectedRarity = nil
        selectedSeries = nil
        dexSort = .numberAsc
        logSort = .recentFirst
        navigation.hangarBuiltOnly = false
    }

    var body: some View {
        @Bindable var nav = navigation
        if store.dexEntries.isEmpty {
            emptyState
        } else if let id = nav.dexDetailCollectionID,
                  let species = store.dexSpecies.first(where: { $0.collectionID == id }) {
            PokemonDetailView(store: store, species: species, onBack: {
                // Back to the log would leave it for the next switch to the grid.
                if !nav.showingCollectionLog { dexReturnAnchor = id }
                nav.dexDetailCollectionID = nil
            }, initialInstanceID: nav.dexDetailInstanceID ?? "", providerNames: providerNames)
                .id(species.collectionID)
                .frame(height: Self.contentHeight)
        } else if showingSeriesList {
            HangarSeriesListView(store: store, selectedSeries: selectedSeries, onSelect: { seriesID in
                selectedSeries = seriesID
                dexReturnAnchor = nil   // a chosen series opens on its first page
                showingSeriesList = false
            }, onBack: { showingSeriesList = false })
                .frame(height: Self.contentHeight)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Picker("", selection: $nav.showingCollectionLog) {
                    Text(store.l.dexTitle).tag(false)
                    Text(store.l.catchLogTitle).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if nav.pickingDisplayPet && !nav.showingCollectionLog {
                    HStack(spacing: 6) {
                        Text(store.l.representativePickPrompt)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                        Spacer()
                        Button(store.l.cancel) { nav.finishDisplayPetPick() }
                            .controlSize(.small)
                    }
                }

                if nav.pickingPreorder && !nav.showingCollectionLog {
                    HStack(spacing: 6) {
                        Text(store.l.preorderPickPrompt)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                        Spacer()
                        Button(store.l.cancel) { nav.finishPreorderPick(purchased: false) }
                            .controlSize(.small)
                    }
                }

                filterToolbar

                if nav.showingCollectionLog {
                    catchLog
                } else {
                    DexGridView(
                        store: store,
                        searchText: searchText,
                        shinyOnly: shinyOnly,
                        sortOption: dexSort,
                        builtOnly: nav.hangarBuiltOnly,
                        selectedRarity: $selectedRarity,
                        selectedSeries: $selectedSeries,
                        returnAnchor: dexReturnAnchor,
                        onOpenSeriesList: { pageAnchor in
                            dexReturnAnchor = pageAnchor
                            showingSeriesList = true
                        },
                        onSelectCell: { cell in
                            if nav.pickingDisplayPet {
                                _ = store.setRepresentativeSpeciesID(store.hangarRepresentativeSpeciesID(cell))
                                nav.finishDisplayPetPick()
                            } else {
                                nav.dexDetailCollectionID = store.hangarDetailCollectionID(cell)
                            }
                        },
                        onResetFilters: resetFilters,
                        preorderPick: nav.pickingPreorder && !nav.showingCollectionLog,
                        onPickPreorder: { entry in
                            preorderChoice = entry.cells.count > 1 ? .modes(entry.cells.map(\.machineID))
                                                                   : .machine(entry.cells[0].machineID)
                        }
                    )
                    // The grid kept its own copy of the anchor; a later rebuild (segment switch) starts on page 1.
                    .onAppear { dexReturnAnchor = nil }
                    // Over the grid's bottom, so the grid does not relayout. Paying happens only from its confirm row.
                    .overlay(alignment: .bottom) {
                        if nav.pickingPreorder, let preorderChoice {
                            PreorderPickPanel(store: store, choice: preorderChoice,
                                              onChooseMode: { self.preorderChoice = .machine($0) },
                                              onConfirm: { if store.buyPreorder($0) { nav.finishPreorderPick(purchased: true) } },
                                              onCancel: { self.preorderChoice = nil })
                        }
                    }
                }
            }
            .frame(height: Self.contentHeight)
            // Switching segment drops the open detail page — `PopoverNavigation.showingCollectionLog`.
        }
    }

    private var filterToolbar: some View {
        // 4, not 6: with three controls beside it the search field has no room to spare — at 6 the English
        // placeholder's ellipsis was clipped.
        HStack(spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 13))
                TextField(store.l.dexSearchPlaceholder, text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .font(.system(size: 13))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(store.l.clearFilters)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 0.5)
            )

            // 「모은 기체만」 is the grid's alone: the build log lists built machines only, and the pre-order
            // pick needs the whole catalog.
            if !navigation.showingCollectionLog && !navigation.pickingPreorder {
                let builtOnly = navigation.hangarBuiltOnly
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        navigation.hangarBuiltOnly.toggle()
                    }
                } label: {
                    Image(systemName: builtOnly ? "checkmark.circle.fill" : "checkmark.circle")
                        .font(.system(size: 13, weight: builtOnly ? .bold : .regular))
                        .foregroundStyle(builtOnly ? Color.accentColor : Color.secondary)
                        .frame(width: 16, height: 16)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(builtOnly ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(builtOnly ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.2), lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
                .help(store.l.filterBuiltOnly)
                .accessibilityLabel(store.l.filterBuiltOnly)
            }

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    shinyOnly.toggle()
                }
            } label: {
                Image(systemName: shinyOnly ? "sparkles" : "sparkle")
                    .font(.system(size: 13, weight: shinyOnly ? .bold : .regular))
                    .foregroundStyle(shinyOnly ? Color.yellow : Color.secondary)
                    .frame(width: 16, height: 16)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(shinyOnly ? Color.yellow.opacity(0.18) : Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(shinyOnly ? Color.yellow.opacity(0.6) : Color.secondary.opacity(0.2), lineWidth: 0.5)
                    )
            }
            .buttonStyle(.plain)
            .help(store.l.filterShinyOnly)
            .accessibilityLabel(store.l.filterShinyOnly)

            Menu {
                if navigation.showingCollectionLog {
                    ForEach(CompanionStore.CatchLogSortOption.allCases) { option in
                        Button {
                            logSort = option
                        } label: {
                            HStack {
                                Text(store.l.label(for: option))
                                if logSort == option {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } else {
                    ForEach(CompanionStore.DexSortOption.allCases) { option in
                        Button {
                            dexSort = option
                        } label: {
                            HStack {
                                Text(store.l.label(for: option))
                                if dexSort == option {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 13))
                    .foregroundStyle(isCustomSortActive ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(isCustomSortActive ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(isCustomSortActive ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.2), lineWidth: 0.5)
                    )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(store.l.sortTitle)
            .accessibilityLabel(store.l.sortTitle)
        }
    }

    /// The build a log row's click should open: the row's own entry when the clicked sprite is its final grade.
    static func detailInstance(for entry: DexEntry, opening collectionID: String, links: [Int: String]) -> String? {
        links[entry.finalID] == collectionID ? entry.id : nil
    }

    /// 포획 로그 — 개체 단위 기록. 필터(요약 헤더)는 고정, 목록만 스크롤한다
    private var catchLog: some View {
        let dexLinks = store.dexLinkTargets   // once for all rows, not per row
        return VStack(alignment: .leading, spacing: 6) {
            DexSummaryHeader(store: store, selected: selectedRarity) { r in
                withAnimation(.easeInOut(duration: 0.15)) {
                    selectedRarity = (selectedRarity == r) ? nil : r
                }
            }
            if visibleEntries.isEmpty {
                emptySearchResults
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            Color.clear.frame(height: 0).id("dexTop")
                            ForEach(visibleEntries) { entry in
                                // Keeps the segment, so Back from the detail page returns to the log.
                                DexEntryRow(store: store, entry: entry, dexLinks: dexLinks) {
                                    logReturnAnchor = entry.id
                                    if let instanceID = Self.detailInstance(for: entry, opening: $0, links: dexLinks) {
                                        navigation.openDexDetail(collectionID: $0, instanceID: instanceID)
                                    } else {
                                        navigation.dexDetailCollectionID = $0
                                    }
                                }
                            }
                        }
                        .reservesScrollerLane()
                    }
                    .frame(maxHeight: .infinity)
                    .task {
                        guard let anchor = logReturnAnchor else { return }
                        logReturnAnchor = nil
                        // The first scroll is placed with estimated heights for the lazy rows. The
                        // rows it reveals are measured afterwards and push the target off its spot
                        // (a row short on CI), so scroll again once they have been laid out.
                        proxy.scrollTo(anchor, anchor: .center)
                        try? await Task.sleep(for: .milliseconds(50))
                        proxy.scrollTo(anchor, anchor: .center)
                    }
                    // 필터·검색·정렬 변경 시 새 결과를 처음부터 보여준다.
                    .onChange(of: selectedRarity) {
                        withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo("dexTop", anchor: .top) }
                    }
                    .onChange(of: searchText) {
                        withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo("dexTop", anchor: .top) }
                    }
                    .onChange(of: shinyOnly) {
                        withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo("dexTop", anchor: .top) }
                    }
                    .onChange(of: logSort) {
                        withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo("dexTop", anchor: .top) }
                    }
                }
            }
        }
    }

    private var emptySearchResults: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "magnifyingglass")
                .font(.system(size: 24))
                .foregroundStyle(.tertiary)
            Text(store.l.noSearchResults)
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            Button(store.l.clearFilters) {
                withAnimation(.easeInOut(duration: 0.15)) {
                    resetFilters()
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 빈 도감 — 안내 문구.
    private var emptyState: some View {
        VStack(spacing: 10) {
            SpriteView(speciesID: nil, size: 96)
            Text(store.l.dexEmptyTitle).font(.callout.weight(.semibold))
            Text(store.l.dexEmptyHint)
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }
}

/// 도감 하단의 대표 설정 액션. 문구는 툴팁·접근성에 유지하되 시각적으로는 아이콘만 써서,
/// 긴 en/es 문구가 선택한 종의 이름·희귀도를 밀어내지 않게 한다.
@MainActor
struct RepresentativeFooterButton: View {
    let localization: L
    let isRepresentative: Bool
    let action: () -> Void

    private var title: String {
        isRepresentative ? localization.representativeFollowCurrent : localization.representativeSet
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: isRepresentative ? "arrow.triangle.2.circlepath" : "star")
        }
        .labelStyle(.iconOnly)
        .help(title)
        .accessibilityLabel(title)
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .fixedSize()
    }
}

/// 도감 페이지 셰브론. `.plain` 버튼은 라벨 프레임만 클릭되는데 13pt 셰브론은 약 7×12pt 라
/// 클릭이 자주 빗나갔다(#379). 글리프는 그대로 두고 히트 영역만 `hitSize` 정사각형으로 넓힌다.
/// 푸터는 18pt 높이로 고정돼 있어 넘치는 부분은 레이아웃을 밀지 않고 위아래로 겹친다.
@MainActor
struct DexPageButton: View {
    static let hitSize: CGFloat = 28
    /// 13pt 셰브론 글리프(약 7pt 폭) 양옆에 생기는 히트 영역 여백.
    static let edgeInset: CGFloat = 10

    let forward: Bool
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
                .frame(width: Self.hitSize, height: Self.hitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Turns scroll-wheel / trackpad events into single page steps for the Dex grid.
/// `scrollingDeltaY` already reflects the natural-scrolling setting, so a negative delta always
/// means "move the content up" (reveal what comes next), exactly like a list would.
struct DexScrollPager {
    /// Accumulated trackpad distance (pt) before a gesture flips the page.
    static let preciseThreshold: CGFloat = 24

    private var accumulated: CGFloat = 0
    private var firedThisGesture = false

    /// +1 = next page, -1 = previous page, 0 = no change.
    mutating func step(deltaY: CGFloat, precise: Bool,
                       phase: NSEvent.Phase, momentumPhase: NSEvent.Phase) -> Int {
        // Wheel notch: one event per notch, one page per notch.
        guard precise else { return Self.direction(deltaY) }
        // The momentum tail belongs to a gesture that has already paged.
        guard momentumPhase.isEmpty else { return 0 }
        if phase.contains(.began) || phase.contains(.mayBegin) {
            accumulated = 0
            firedThisGesture = false
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            accumulated = 0
            firedThisGesture = false
            return 0
        }
        guard !firedThisGesture else { return 0 }
        accumulated += deltaY
        guard abs(accumulated) >= Self.preciseThreshold else { return 0 }
        let result = Self.direction(accumulated)
        accumulated = 0
        // Phase-less precise devices have no gesture boundary, so only latch real gestures.
        firedThisGesture = !phase.isEmpty
        return result
    }

    static func pageAfterScroll(current: Int, pageCount: Int, step: Int) -> Int {
        min(max(0, current + step), max(0, pageCount - 1))
    }

    /// The page that shows `id` — where Back from a detail page lands. 0 when `id` is nil or
    /// filtered out, the same page a fresh grid opens on.
    static func page(containing id: String?, in ids: [String], pageSize: Int) -> Int {
        guard let id, let index = ids.firstIndex(of: id) else { return 0 }
        return index / pageSize
    }

    private static func direction(_ deltaY: CGFloat) -> Int {
        deltaY < 0 ? 1 : (deltaY > 0 ? -1 : 0)
    }
}

/// Background view that feeds scroll events over its bounds to `onStep`. A local monitor (not a
/// `scrollWheel(with:)` override) keeps clicks and hover on the cells above it untouched.
private struct ScrollWheelPager: NSViewRepresentable {
    let onStep: (Int) -> Void

    func makeNSView(context: Context) -> PagerView { PagerView() }
    func updateNSView(_ view: PagerView, context: Context) { view.onStep = onStep }

    final class PagerView: NSView {
        var onStep: ((Int) -> Void)?
        private var pager = DexScrollPager()
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      self.bounds.contains(self.convert(event.locationInWindow, from: nil))
                else { return event }
                let step = self.pager.step(deltaY: event.scrollingDeltaY,
                                           precise: event.hasPreciseScrollingDeltas,
                                           phase: event.phase, momentumPhase: event.momentumPhase)
                if step != 0 { self.onStep?(step) }
                return nil
            }
        }
    }
}

/// 격납고 — 보유 기체만 작품 순서·기체 번호순으로, 한 페이지 16칸(4열×4행) 고정 격자. 칸 하나 = 기체 하나.
@MainActor
private struct DexGridView: View {
    let store: CompanionStore
    let searchText: String
    let shinyOnly: Bool
    let sortOption: CompanionStore.DexSortOption
    /// 「모은 기체만」: the silhouettes of machines not built yet are left out. The pre-order pick ignores it.
    let builtOnly: Bool
    @Binding var selectedRarity: Rarity?
    @Binding var selectedSeries: String?
    /// Opens the series list. The argument is a machine on the current page (`hangarDetailCollectionID`),
    /// so Back from the list can return to this page.
    let onOpenSeriesList: (String?) -> Void
    let onSelectCell: (HangarCell) -> Void
    let onResetFilters: () -> Void
    /// The pre-order pick (§7.3): every catalog machine, drawn at its top grade, finished ones disabled.
    let preorderPick: Bool
    /// A pickable cell tapped in the pre-order pick.
    let onPickPreorder: (HangarEntry) -> Void

    /// nil = the page that shows `returnAnchor` (Back from a detail page). Paging or filtering sets it.
    @State private var page: Int?
    /// The detail page (`DexSpecies.collectionID`) that was just closed. Only picks the page of its
    /// machine; nothing is selected.
    /// State, not a `let`: the parent clears its copy once the grid appears, which must not move the page.
    @State private var returnAnchor: String?
    /// 선택한 칸(기체 번호) — 하단 줄에 형식번호·이름·희귀도를 띄운다.
    @State private var selectedID: Int?

    private static let columns = 4
    private static let rows = 4
    private static let pageSize = columns * rows      // 16
    private static let spacing: CGFloat = 4

    /// `returnAnchor` = the detail page that was just closed. The grid opens on its machine's page,
    /// set here rather than in `onAppear`, which would flash page 1 for a frame first.
    init(store: CompanionStore, searchText: String, shinyOnly: Bool,
         sortOption: CompanionStore.DexSortOption, builtOnly: Bool, selectedRarity: Binding<Rarity?>,
         selectedSeries: Binding<String?>,
         returnAnchor: String?,
         onOpenSeriesList: @escaping (String?) -> Void,
         onSelectCell: @escaping (HangarCell) -> Void,
         onResetFilters: @escaping () -> Void,
         preorderPick: Bool,
         onPickPreorder: @escaping (HangarEntry) -> Void) {
        self.store = store
        self.searchText = searchText
        self.shinyOnly = shinyOnly
        self.sortOption = sortOption
        self.builtOnly = builtOnly
        _selectedRarity = selectedRarity
        _selectedSeries = selectedSeries
        self.onOpenSeriesList = onOpenSeriesList
        self.onSelectCell = onSelectCell
        self.onResetFilters = onResetFilters
        self.preorderPick = preorderPick
        self.onPickPreorder = onPickPreorder
        _returnAnchor = State(initialValue: returnAnchor)
    }

    var body: some View {
        // The pick's header counts the whole pick list (decision 7). Its status map builds a collection
        // snapshot, so it is read once here.
        let statuses = preorderPick ? store.preorderPickStatuses : [:]
        let all = preorderPick ? store.preorderPickCells() : store.hangarCells
        let filtered = preorderPick
            ? store.preorderPickCells(query: searchText, rarity: selectedRarity, variantOnly: shinyOnly,
                                      series: selectedSeries, sort: sortOption)
            : store.filteredHangarCells(
                query: searchText,
                rarity: selectedRarity,
                variantOnly: shinyOnly,
                series: selectedSeries,
                sort: sortOption,
                includeUnbuilt: !builtOnly
            )
        let visible = HangarEntry.grouped(filtered, catalog: store.catalog)
        let anchorMachine = returnAnchor.flatMap(Int.init).flatMap { store.catalog.machine(speciesID: $0) }
        let preferredID = selectedID ?? anchorMachine?.id
        let pageCount = max(1, (visible.count + Self.pageSize - 1) / Self.pageSize)
        let current = min(page ?? DexScrollPager.page(containing: anchorMachine.map { String($0.hangarID) },
                                                      in: visible.map { String($0.id) },
                                                      pageSize: Self.pageSize),
                          pageCount - 1)
        let slice = Array(visible.dropFirst(current * Self.pageSize).prefix(Self.pageSize))

        VStack(alignment: .leading, spacing: 6) {
            header(HangarEntry.grouped(all, catalog: store.catalog).map { $0.displayed(preferredID: preferredID) },
                   pageAnchor: slice.first.map { store.hangarDetailCollectionID($0.displayed(preferredID: preferredID)) })
            if visible.isEmpty {
                emptySearchResults
            } else {
                grid(slice, preferredID: preferredID, statuses: statuses)
                    .background(ScrollWheelPager { step in
                        let next = DexScrollPager.pageAfterScroll(current: current, pageCount: pageCount, step: step)
                        if next != current { page = next; selectedID = nil }
                    })
                // The pick's footer is the pager only.
                footer(preorderPick ? [] : slice.map { $0.displayed(preferredID: preferredID) },
                       current: current, pageCount: pageCount)
            }
        }
        .onChange(of: searchText) { page = 0; selectedID = nil }
        .onChange(of: shinyOnly) { page = 0; selectedID = nil }
        .onChange(of: sortOption) { page = 0; selectedID = nil }
        .onChange(of: builtOnly) { page = 0; selectedID = nil }
        .onChange(of: selectedRarity) { page = 0; selectedID = nil }
        .onChange(of: selectedSeries) { page = 0; selectedID = nil }
        .task { await store.backfillMissingDexNames() }
    }

    private var emptySearchResults: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "magnifyingglass")
                .font(.system(size: 24))
                .foregroundStyle(.tertiary)
            Text(store.l.noSearchResults)
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            Button(store.l.clearFilters) {
                withAnimation(.easeInOut(duration: 0.15)) {
                    onResetFilters()
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(_ all: [HangarCell], pageAnchor: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(store.l.hangarTitle).font(.callout.weight(.semibold))
                Text(store.l.hangarMachineTotal(all.count)).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                earnedMedals
            }
            seriesRow(pageAnchor: pageAnchor)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(rarityDisplayOrder, id: \.self) { r in
                        let count = all.lazy.filter { store.catalog.machine(id: $0.machineID)?.rarity == r }.count
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                selectedRarity = (selectedRarity == r) ? nil : r
                                page = 0
                                selectedID = nil
                            }
                        } label: {
                            RarityTally(label: store.l.rarityLabel(r), count: count,
                                        color: rarityColor(r), isSelected: selectedRarity == r)
                        }
                        .buttonStyle(.plain)
                        .disabled(count == 0)
                        .help(store.l.dexFilterHint)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 작품 줄 — 지금 고른 작품과 진행도(없으면 "전체")를 보여주고, 누르면 작품 목록을 연다.
    /// 고른 작품이 있으면 ✕ 로 바로 푼다. 셰브론도 같은 목록을 여는 버튼이다 — ✕ 가 그 사이에 끼어
    /// 줄 전체를 버튼 하나로 묶을 수 없다(버튼 안의 버튼은 클릭이 어디로 갈지 보장되지 않는다).
    private func seriesRow(pageAnchor: String?) -> some View {
        let selected = store.dexCompletions.first { $0.seriesID == selectedSeries }
        return HStack(spacing: 0) {
            Button { onOpenSeriesList(pageAnchor) } label: {
                HStack(spacing: 6) {
                    Text(store.l.hangarSeriesLabel).foregroundStyle(.secondary).fixedSize()
                    Text(selected.map { store.seriesName($0.seriesID) } ?? store.l.hangarSeriesAll)
                        .fontWeight(.semibold).lineLimit(1)
                    if let selected {
                        Text("\(selected.builtMachines)/\(selected.totalMachines)")
                            .fontWeight(.bold).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 8).padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if selected != nil {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        selectedSeries = nil
                        page = 0
                        selectedID = nil
                    }
                } label: {
                    // 줄 높이만큼의 히트 영역 — 빗나간 클릭이 옆의 "목록 열기"로 가지 않게.
                    Image(systemName: "xmark.circle.fill")
                        .padding(.horizontal, 5)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(store.l.hangarSeriesClear)
                .accessibilityLabel(store.l.hangarSeriesClear)
            }
            Button { onOpenSeriesList(pageAnchor) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.leading, 3).padding(.trailing, 8)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.2), lineWidth: 0.5))
    }

    /// 격납고 전체·전용기 전체 완성 메달 줄. 하나도 없으면 공간을 차지하지 않는다.
    @ViewBuilder private var earnedMedals: some View {
        let badges = store.earnedDexBadges.filter {
            // 작품 메달은 작품 목록에서 이미 드러나므로 전체 티어만 헤더에 모은다.
            $0.seriesID == nil
        }
        if !badges.isEmpty {
            HStack(spacing: 3) {
                ForEach(badges, id: \.notificationKey) { badge in
                    DexBadgeMedal(art: WorkshopArt(badge: badge), help: store.dexBadgeLabel(badge))
                }
            }
        }
    }

    private func grid(_ slice: [HangarEntry], preferredID: Int?, statuses: [Int: PreorderPickStatus]) -> some View {
        VStack(spacing: Self.spacing) {
            ForEach(0..<Self.rows, id: \.self) { row in
                HStack(spacing: Self.spacing) {
                    ForEach(0..<Self.columns, id: \.self) { col in
                        let i = row * Self.columns + col
                        if i < slice.count {
                            let entry = slice[i]
                            let cell = entry.displayed(preferredID: preferredID)
                            // A cell with several modes is complete only when every mode is.
                            let pick = preorderPick
                                ? PreorderPickStatus.combined(entry.cells.map { statuses[$0.machineID] ?? .complete })
                                : nil
                            HangarMachineCell(store: store, cell: cell,
                                              isSelected: selectedID == cell.machineID,
                                              isRepresentative: store.isRepresentative(cell),
                                              preorderPick: pick,
                                              isPreordered: entry.cells.contains {
                                                  $0.machineID == store.state.preorder?.machineID
                                              }) {
                                if let pick {
                                    if pick == .available { onPickPreorder(entry) }
                                } else {
                                    selectedID = cell.machineID
                                    if cell.isBuilt { onSelectCell(cell) }
                                }
                            }
                            .overlay(alignment: .topTrailing) {
                                let built = entry.cells.filter(\.isBuilt)
                                // The pick chooses among modes in its own panel.
                                if !preorderPick, built.count > 1 {
                                    Menu {
                                        ForEach(built) { mode in
                                            Button(store.machineName(mode.machineID)) {
                                                selectedID = mode.machineID
                                                onSelectCell(mode)
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "square.stack")
                                    }
                                    .menuStyle(.borderlessButton)
                                    .fixedSize()
                                    .accessibilityLabel(store.l.hangarModes)
                                }
                            }
                            .frame(maxWidth: .infinity)
                        } else {
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func footer(_ slice: [HangarCell], current: Int, pageCount: Int) -> some View {
        HStack(spacing: 8) {
            if let sel = slice.first(where: { $0.machineID == selectedID }), !sel.isBuilt,
               let machine = store.catalog.machine(id: sel.machineID) {
                // 실루엣은 이름·희귀도를 숨긴다 — 형식번호만 단서로 남긴다.
                Text("\(machine.modelNumber) \(store.hangarCellName(sel)) · \(store.l.hangarNotBuilt)")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            } else if let sel = slice.first(where: { $0.machineID == selectedID }),
               let machine = store.catalog.machine(id: sel.machineID) {
                // 칸은 형식번호·스프라이트·이름·등급만 보여주므로 희귀도가 선택으로 얻는 정보다.
                Text("\(machine.modelNumber) \(store.machineName(sel.machineID)) · \(store.l.rarityLabel(machine.rarity))")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                let isRepresentative = store.isRepresentative(sel)
                RepresentativeFooterButton(localization: store.l,
                                           isRepresentative: isRepresentative) {
                    _ = store.setRepresentativeSpeciesID(isRepresentative ? nil : store.hangarRepresentativeSpeciesID(sel))
                }
            }
            Spacer(minLength: 4)
            if pageCount > 1 {
                // 넓힌 히트 영역의 여백이 곧 셰브론↔숫자 간격이다. 바깥 음수 패딩으로 글리프를
                // 원래 자리(우측 끝)에 두고, 넘친 히트 영역은 팝오버 여백 쪽으로 뻗게 한다.
                HStack(spacing: 0) {
                    DexPageButton(forward: false, label: store.l.dexPagePrev) {
                        page = max(0, current - 1); selectedID = nil
                    }
                    .disabled(current == 0)
                    Text("\(current + 1) / \(pageCount)")
                        .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(store.l.dexPageLabel(current + 1, pageCount))
                    DexPageButton(forward: true, label: store.l.dexPageNext) {
                        page = min(pageCount - 1, current + 1); selectedID = nil
                    }
                    .disabled(current == pageCount - 1)
                }
                .padding(.horizontal, -DexPageButton.edgeInset)
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .frame(height: 18)
    }
}

/// Scrollable species + individual page. A hangar species may aggregate several builds, so the
/// picker selects the exact persisted individual.
@MainActor
struct PokemonDetailView: View {
    let store: CompanionStore
    let species: CompanionStore.DexSpecies
    let onBack: () -> Void
    private let providerNames: [String: String]
    private let spriteStore: SpriteStore
    @State private var selectedInstanceID = ""
    @State private var selectedShiny: Bool?

    init(store: CompanionStore, species: CompanionStore.DexSpecies,
         onBack: @escaping () -> Void, selectedShiny: Bool? = nil, initialInstanceID: String = "",
         providerNames: [String: String] = [:],
         spriteStore: SpriteStore = .shared) {
        self.store = store
        self.species = species
        self.onBack = onBack
        self.providerNames = providerNames
        self.spriteStore = spriteStore
        _selectedShiny = State(initialValue: selectedShiny)
        _selectedInstanceID = State(initialValue: initialInstanceID)
    }

    private var displayedSpecies: CompanionStore.DexSpecies { species }

    private var allIndividuals: [DexEntry] {
        store.pokemonIndividuals(speciesID: species.id)
    }
    private var displayedShiny: Bool {
        if let selectedShiny,
           selectedShiny ? displayedSpecies.isShiny : displayedSpecies.hasNormal { return selectedShiny }
        return allIndividuals.first?.isShiny ?? displayedSpecies.isShiny
    }
    private var individuals: [DexEntry] {
        allIndividuals.filter { $0.isShiny == displayedShiny }
    }
    private var individual: DexEntry? {
        individuals.first { $0.id == selectedInstanceID } ?? individuals.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(action: onBack) {
                    Label(store.l.back, systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                Spacer()
                Text(profile?.modelNumber ?? "#\(species.id)").font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let cell = hangarCell { gradeRow(cell) }
                    if displayedSpecies.hasNormal && displayedSpecies.isShiny { appearancePicker }
                    identityHeader
                    if individuals.count > 1 { individualPicker }
                    if individuals.isEmpty {
                        Text(store.l.dexAppearancePreview).font(.callout).foregroundStyle(.secondary)
                    }
                    if let individual,
                       let summary = BuildRecordSummary(entry: individual, isRaising: store.isActiveDexEntry(individual),
                                                        providerNames: providerNames) {
                        BuildRecordCard(summary: summary, l: store.l, locale: store.language.displayLocale)
                    }
                    if let profile { profileSection(profile, entry: individual) }
                }
                .padding(.bottom, 8)
                .reservesScrollerLane()
            }
        }
        .task {
            if selectedInstanceID.isEmpty { selectedInstanceID = individuals.first?.id ?? "" }
        }
    }

    /// The machine behind this species; nil for anything else.
    private var profile: MachineProfile? { store.catalog.profile(speciesID: species.id) }

    /// The hangar cell of the machine behind a Gunpla species; nil for anything else.
    private var hangarCell: HangarCell? {
        GunplaID.decode(species.id).flatMap { store.hangarCell(machineID: $0.machineID) }
    }

    /// 등급별 스프라이트 줄 — 보유 등급은 스프라이트, 미보유는 실루엣.
    private func gradeRow(_ cell: HangarCell) -> some View {
        let owned = cell.ownedGrades.intersection(cell.releasedGrades).count
        return VStack(alignment: .leading, spacing: 6) {
            Text(store.l.hangarGradesOwned(owned, of: cell.releasedGrades.count)).font(.callout.weight(.semibold))
            HStack(spacing: 6) {
                ForEach(cell.releasedGrades, id: \.self) { grade in
                    let isOwned = cell.ownedGrades.contains(grade)
                    VStack(spacing: 2) {
                        let sprite = SpriteView(speciesID: GunplaID.encode(machineID: cell.machineID, grade: grade),
                                                size: 44)
                            .frame(width: 44, height: 44)
                        if isOwned {
                            sprite
                        } else {
                            // Silhouette: the sprite's shape only, in a flat tint.
                            Color.primary.opacity(0.3).frame(width: 44, height: 44).mask { sprite }
                        }
                        Text(grade.label)
                            .font(.system(size: 10, weight: isOwned ? .bold : .regular, design: .rounded))
                            .foregroundStyle(isOwned ? .primary : .secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(grade.label)
                    .accessibilityValue(isOwned ? "" : store.l.hangarNotOwned)
                }
            }
        }
    }

    private var identityHeader: some View {
        let species = displayedSpecies
        return HStack(spacing: 14) {
            SpriteView(speciesID: species.id, size: 104, animated: true,
                       shiny: displayedShiny, spriteStore: spriteStore)
                .frame(width: 104, height: 104)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(species.name).font(.title3.weight(.bold))
                    Spacer(minLength: 8)
                    Text(store.l.rarityLabel(species.rarity))
                        .font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                }
                if displayedShiny {
                    HStack(spacing: 3) {
                        WorkshopIcon(.customMark, size: 12)
                        Text(store.l.dexShinyLabel).font(.callout)
                    }
                }
                if let individual, store.isActiveDexEntry(individual) { Text(store.l.dexRaising).font(.callout).foregroundStyle(Color.accentColor) }
                let isRepresentative = store.isRepresentative(species)
                RepresentativeFooterButton(localization: store.l,
                                           isRepresentative: isRepresentative) {
                    _ = store.setRepresentativeSpeciesID(isRepresentative ? nil : species.id)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var appearancePicker: some View {
        Picker(store.l.dexAppearance, selection: Binding(
            get: { displayedShiny }, set: { selectedShiny = $0; selectedInstanceID = "" })) {
            Text(store.l.dexNormalLabel).tag(false)
            Text(store.l.dexShinyLabel).tag(true)
        }
        .pickerStyle(.segmented)
    }

    private var individualPicker: some View {
        Picker(store.l.pokemonIndividual, selection: Binding(
            get: { individual?.id ?? "" }, set: { selectedInstanceID = $0 })) {
            ForEach(Array(individuals.enumerated()), id: \.element.id) { index, entry in
                Text(individualLabel(entry, index: index)).tag(entry.id)
            }
        }
        .pickerStyle(.menu)
    }

    private func individualLabel(_ entry: DexEntry, index: Int) -> String {
        let appearance = entry.isShiny ? store.l.dexShinyLabel : store.l.dexNormalLabel
        let date = entry.caughtAt.map {
            $0.formatted(Date.FormatStyle(date: .numeric, time: .omitted)
                .locale(Locale(identifier: store.language.rawValue)))
        } ?? (store.isActiveDexEntry(entry) ? store.l.dexRaising : "—")
        return "#\(index + 1) · \(appearance) · \(date)"
    }

    /// Model number, affiliation, series and the grades the kit was released in.
    private func profileSection(_ profile: MachineProfile, entry: DexEntry?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                valuePair(store.l.machineModelNumber, profile.modelNumber)
                valuePair(store.l.machineAffiliation, store.l.factionName(profile.factionKey))
            }
            valuePair(store.l.machineSeries, store.seriesName(profile.seriesID))
            if let prayers = entry?.prayers, prayers.count > 0 {
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.l.prayerBornWith(prayers.count)).font(.callout)
                    Text(store.l.prayerReachedHeaven)
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                detailTitle(store.l.machineReleasedGrades)
                HStack(spacing: 5) {
                    ForEach(profile.releasedGrades, id: \.self) { grade in
                        Badge(grade.label, tint: .secondary, style: .tinted, size: 10)
                    }
                }
            }
        }
        .detailCard()
    }

    private func detailTitle(_ text: String) -> some View {
        Text(text).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
    }

    private func valuePair(_ label: String, _ value: String, suffix: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value + (suffix.map { " · \($0)" } ?? "")).font(.callout.weight(.semibold))
        }
    }

}

extension View {
    func detailCard() -> some View {
        self.padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
    }
}

private extension Array where Element == String {
    func uniqued() -> [String] {
        reduce(into: []) { result, value in if !result.contains(value) { result.append(value) } }
    }
}

/// 격납고 한 칸 = 기체 하나 — 형식번호 + 최고 보유 등급 스프라이트 + 이름 + 출시 등급 라벨(보유는 강조, 미보유는 흐리게).
/// 정적 스프라이트만 쓴다(animated 생략) — 한 페이지 16칸을 GIF 로 동시 재생하면 CPU 가 안 된다.
@MainActor
struct HangarMachineCell: View {
    let store: CompanionStore
    let cell: HangarCell
    let isSelected: Bool
    let isRepresentative: Bool
    /// The pre-order pick's status for this cell; nil = the normal hangar.
    var preorderPick: PreorderPickStatus? = nil
    /// The normal hangar marks the pre-ordered machine's cell.
    var isPreordered = false
    let onTap: () -> Void
    @State private var isHovered = false

    private static let thumb: CGFloat = 50

    /// A 50pt thumb cannot hold both the grade mark (bottom-trailing) and the RAISING badge (bottom),
    /// so the raising cell drops the mark; its bold grade in the grade row still shows the current grade.
    static func showsSpriteGradeBadge(isRaising: Bool) -> Bool { !isRaising }

    /// Pick mode draws the top released grade; otherwise the highest owned grade, or the first for a silhouette.
    static func spriteGrade(_ cell: HangarCell, preorderPick: Bool) -> GunplaGrade {
        preorderPick ? cell.releasedGrades[cell.releasedGrades.count - 1]
                     : cell.ownedGrades.max() ?? cell.releasedGrades[0]
    }

    private var machine: MachineRecord? { store.catalog.machine(id: cell.machineID) }
    /// Pick mode names every machine, built or not, so the player knows what they pre-order.
    private var name: String { preorderPick == nil ? store.hangarCellName(cell) : store.machineName(cell.machineID) }
    /// Why the pick cannot take this cell; nil when it can, and in the normal hangar.
    private var pickBlockedLabel: String? {
        switch preorderPick {
        case .complete: store.l.preorderCompleteLabel
        case .building: store.l.preorderBuildingLabel
        case .available, nil: nil
        }
    }
    private var blockedOpacity: Double { pickBlockedLabel == nil ? 1 : 0.45 }
    /// The badge over the sprite's bottom: the pick's blocked reason, or the normal hangar's RAISING.
    private var showsBottomBadge: Bool { preorderPick == nil ? cell.isRaising : pickBlockedLabel != nil }

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 1) {
                sprite
                    .frame(width: Self.thumb, height: Self.thumb)
                    .opacity(blockedOpacity)
                    // Keep the raising badge over the sprite to leave room for the name. The pre-order
                    // mark sits at the bottom-leading corner, lifted above the badge when there is one.
                    .overlay(alignment: .bottom) {
                        VStack(spacing: 1) {
                            if isPreordered {
                                WorkshopIcon(.box, size: 12, label: store.l.preorderTitle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if let pickBlockedLabel {
                                Badge(pickBlockedLabel.uppercased(), tint: preorderPick == .building ? .accent : .secondary,
                                      style: .tinted, size: 10)
                                    .background(.regularMaterial, in: Capsule())
                                    .fixedSize()
                            } else if preorderPick == nil, cell.isRaising {
                                raisingBadge.fixedSize()
                            }
                        }
                    }
                Text(name)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .opacity(blockedOpacity)
                gradeLabels.opacity(blockedOpacity)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 10)   // room for the model-number tag above the sprite
            .overlay(alignment: .topLeading) { modelTag.opacity(blockedOpacity) }
            .overlay(alignment: .topTrailing) {
                // Custom-unit marker.
                if cell.isVariant {
                    WorkshopIcon(.customMark, size: 12, label: store.l.hangarVariantLabel)
                        .padding(.horizontal, 2)
                        .background(.regularMaterial, in: Capsule())
                }
            }
            .padding(2)
            // 대표 = 영속적인 accent 배경, 방금 클릭한 칸 = accent 테두리.
            .background(isRepresentative ? Color.accentColor.opacity(0.16)
                                         : Color.secondary.opacity(isSelected ? 0.16 : cell.isBuilt ? 0.06 : 0.03))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor, lineWidth: 1.5)
                }
            }
            // 호버 = 클릭 가능 피드백. 그림자는 카드 모양에만 건다.
            .background {
                if isHovered {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                }
            }
            .scaleEffect(isHovered ? 1.04 : 1)
            .animation(.easeOut(duration: 0.12), value: isHovered)
        }
        .buttonStyle(.plain)
        // A finished or building machine cannot be pre-ordered: no tap, no hover feedback (its content is
        // dimmed in the body, so the blocked badge stays at full strength).
        .disabled(pickBlockedLabel != nil)
        .onHover { isHovered = $0 && pickBlockedLabel == nil }
        .help(tooltip)
        .accessibilityLabel(tooltip)
        .contextMenu {
            if cell.isBuilt {
                Button {
                    _ = store.setRepresentativeSpeciesID(isRepresentative ? nil : store.hangarRepresentativeSpeciesID(cell))
                } label: {
                    Label(isRepresentative ? store.l.representativeFollowCurrent : store.l.representativeSet,
                          systemImage: isRepresentative ? "arrow.triangle.2.circlepath" : "star")
                }
            }
        }
    }

    /// A built machine shows its highest owned grade; a silhouette is its first released grade filled
    /// with a faint primary colour, so it reads in light and dark mode and gives away no colours.
    /// The pre-order pick draws both at the top released grade (`spriteGrade`).
    @ViewBuilder private var sprite: some View {
        let speciesID = GunplaID.encode(machineID: cell.machineID,
                                        grade: Self.spriteGrade(cell, preorderPick: preorderPick != nil))
        if cell.isBuilt {
            SpriteView(speciesID: speciesID, size: Self.thumb,
                       showsGradeBadge: Self.showsSpriteGradeBadge(isRaising: showsBottomBadge))
        } else {
            Color.primary.opacity(0.28)
                .mask(SpriteView(speciesID: speciesID, size: Self.thumb, showsGradeBadge: false))
                .accessibilityHidden(true)
        }
    }

    /// 출시 등급을 순서대로 — 보유 등급은 굵게, 미보유는 흐리게.
    /// The released grades, at the largest size where the whole row fits. Each label used to shrink on its
    /// own, so a six-grade row cut the longest one short ("Ver.Ka" read "Ve…").
    private var gradeLabels: some View {
        ViewThatFits(in: .horizontal) {
            gradeRow(size: 8)
            gradeRow(size: 7)
            gradeRow(size: 6)
        }
    }

    private func gradeRow(size: CGFloat) -> some View {
        HStack(spacing: 2) {
            ForEach(cell.releasedGrades, id: \.self) { grade in
                let owned = cell.ownedGrades.contains(grade)
                Text(grade.label)
                    .font(.system(size: size, weight: owned ? .heavy : .regular, design: .rounded))
                    .foregroundStyle(owned ? Color.primary : Color.secondary)
                    .opacity(owned ? 1 : 0.45)
                    .fixedSize()
            }
        }
    }

    /// material 판 — 어두운 스프라이트 위에서도 읽히게. 글자색 = 희귀도.
    private var modelTag: some View {
        HStack(spacing: 2) {
            Text(machine?.modelNumber ?? "#\(cell.machineID)")
                .lineLimit(1)
            if isRepresentative {
                Image(systemName: "star.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
        }
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(cell.isBuilt ? rarityColor(machine?.rarity) : Color.secondary)
        .padding(.horizontal, 2)
        .background(.regularMaterial, in: Capsule())
    }

    /// "키우는 중"은 현재 개체의 기체 칸에만 표시한다. material 을 한 겹 깔아 대비를 확보한다.
    private var raisingBadge: some View {
        Badge(store.l.dexRaising.uppercased(), tint: .accent, style: .tinted, size: 10)
            .background(.regularMaterial, in: Capsule())
    }

    /// 툴팁과 접근성 라벨이 같은 문장을 쓴다 — 칸이 글자로 못 보여주는 희귀도·보유 등급 수를 담는다.
    private var tooltip: String {
        var parts = ["\(machine?.modelNumber ?? "#\(cell.machineID)") \(name)"]
        // The pre-order mark and the pick's blocked reason are drawn, so the tooltip says them too.
        let marks = [isPreordered ? store.l.preorderTitle : nil, pickBlockedLabel].compactMap { $0 }
        guard cell.isBuilt else {
            return (parts + [store.l.hangarNotBuilt,
                             store.l.hangarGradesOwned(0, of: cell.releasedGrades.count)] + marks).joined(separator: " · ")
        }
        if let machine { parts.append(store.l.rarityLabel(machine.rarity)) }
        parts.append(store.l.hangarGradesOwned(cell.ownedGrades.intersection(cell.releasedGrades).count,
                                               of: cell.releasedGrades.count))
        if cell.isVariant { parts.append(store.l.hangarVariantLabel) }
        if cell.isRaising { parts.append(store.l.dexRaising) }
        if isRepresentative { parts.append(store.l.representativeBadge) }
        return (parts + marks).joined(separator: " · ")
    }
}

/// 포획 로그 한 항목 — 희귀도·성격 헤더 + 진화 체인 스프라이트(각 밑에 종 이름) + 잡은 시각.
/// 체인 각 종의 이름은 저장분이 있으면 body 에서 즉시(플래시 없음), 없으면(구버전) .task 로 조회 후 백필.
@MainActor
private struct DexEntryRow: View {
    let store: CompanionStore
    let entry: DexEntry
    let dexLinks: [Int: String]
    let onOpenDexEntry: (String) -> Void
    @State private var resolved: [Int: String] = [:]

    /// 카드 안쪽 여백. 진화 라인이 쓸 수 있는 폭 계산과 단일 소스를 공유한다.
    private static let cardPadding: CGFloat = 8

    var body: some View {
        // 저장분 우선(즉시·언어대응), 없으면 async 로 채운 resolved 사용.
        let names = store.dexStoredChainNames(entry) ?? (resolved.isEmpty ? nil : resolved)
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Badge(store.l.rarityLabel(entry.rarity).uppercased(), tint: .rarity(entry.rarity), size: 10)
                if store.isActiveDexEntry(entry) {
                    Badge(store.l.dexRaising.uppercased(), tint: .accent, style: .tinted, size: 10)
                } else if entry.isReleased {
                    // 놓아준 개체 — 종은 도감에 남지만 이 개체는 끝까지 키우지 않았다.
                    // 중립색(secondary)으로 둔다: 실패가 아니라 다른 종류의 기록이라 경고색은 과하다.
                    Badge(store.l.dexReleased.uppercased(), tint: .secondary, style: .tinted, size: 10)
                }
                if entry.isShiny {
                    WorkshopIcon(.customMark, size: 12, label: store.l.dexShinyLabel)
                }
                Spacer()
            }
            EvoLineView(nodes: entry.chainOrder.map { EvoLineItem(.species($0), .done) },
                        mysteryLabel: store.l.unknownNextEvolution, language: store.language, thumb: 68,
                        shiny: entry.isShiny, names: names,
                        maxWidth: PopoverMetrics.scrollContentWidth - Self.cardPadding * 2,
                        nameFontSize: 11, nameLineLimit: 2, nameMinimumScaleFactor: 1,
                        dexLinks: dexLinks, onOpenDexEntry: onOpenDexEntry)
            if let caughtAt = entry.caughtAt {
                Text(caughtAt, style: .relative).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(Self.cardPadding)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .task(id: "\(entry.id)-\(store.language.rawValue)") {
            resolved = await store.dexResolveChainNames(entry)
        }
    }
}
