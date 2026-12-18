import Foundation
import zlib

/// Errors thrown while importing a custom OS cursor pack created with an external AI or editor.
public enum CursorPackImportError: Error, Equatable, Sendable, LocalizedError {
    case fileUnreadable
    case fileTooLarge(maxMegabytes: Int)
    case unsupportedFormat
    case invalidArchive
    case unsupportedArchiveFeature
    case unsafeArchiveEntry
    case invalidManifest
    case missingRequiredRoles([CursorPackRole])
    case invalidImage(CursorPackRole?)
    case opaqueBackground(CursorPackRole?)
    case invalidPack

    public var errorDescription: String? {
        switch self {
        case .fileUnreadable:
            return L("error.import.fileUnreadable")
        case .fileTooLarge(let maxMegabytes):
            return L("error.import.fileTooLarge", maxMegabytes)
        case .unsupportedFormat:
            return L("error.import.unsupportedFormat")
        case .invalidArchive:
            return L("error.import.invalidArchive")
        case .unsupportedArchiveFeature:
            return L("error.import.unsupportedArchiveFeature")
        case .unsafeArchiveEntry:
            return L("error.import.unsafeArchiveEntry")
        case .invalidManifest:
            return L("error.import.invalidManifest")
        case .missingRequiredRoles(let roles):
            let list = roles.map { "\($0.rawValue).png" }.joined(separator: ", ")
            return L("error.import.missingRequiredRoles", list)
        case .invalidImage(let role):
            if let role {
                return L("error.import.invalidImageRole", role.rawValue)
            }
            return L("error.import.invalidImageSheet")
        case .opaqueBackground(let role):
            if let role {
                return L("error.import.opaqueBackgroundRole", role.rawValue)
            }
            return L("error.import.opaqueBackgroundSheet")
        case .invalidPack:
            return L("error.import.invalidPack")
        }
    }
}

/// Builds copy-paste prompts for external AI tools (Gemini, ChatGPT, Claude, etc.)
/// and safely imports the resulting ZIP archives, unzipped folders, or 2×2 sprite sheets.
public enum CursorPackExternalImporter {
    public static let maxArchiveBytes = 40 * 1024 * 1024
    public static let maxEntryUncompressedBytes = 20 * 1024 * 1024
    public static let maxTotalUncompressedBytes = 50 * 1024 * 1024
    public static let maxArchiveEntries = 128

    public static let supportedAnimationPresets: [CursorRasterAnimationPreset] = [
        .softBreathe,
        .petalDrift,
        .floatingSpores,
        .starTwinkle,
        .edgeGlow,
        .rgbSpectrum,
        .glassCaustic,
        .prismRefract,
        .bladeGlint,
        .calmGlow,
        .none,
    ]

    private static let supportedImageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp"]
    private static let defaultProvisionalPalette = CursorPackPalette(
        primary: "#2B303A",
        secondary: "#6C7484",
        accent: "#4F8EF7",
        outline: "#111318",
        glow: "#4F8EF766"
    )

    // MARK: - External AI Prompt Builder

    /// Generates a self-contained task prompt that can be pasted into any external AI
    /// to produce a ready-to-import Pointe cursor pack ZIP (or 2×2 PNG sprite sheet).
    public static func buildPrompt(
        theme: String,
        animated: Bool,
        language: AppLanguage
    ) -> String {
        let trimmedTheme = theme.trimmingCharacters(in: .whitespacesAndNewlines)
        switch language {
        case .ru:
            let themeLine = trimmedTheme.isEmpty
                ? "[ОПИШИТЕ ТЕМУ, например: пушистая кроличья лапка]"
                : trimmedTheme
            let animationExample = animated ? "softBreathe" : "none"
            let animationHint = animated
                ? "Подбери `animation` строго под материал (без блеска на матовых/меховых предметах):"
                : "Анимация отключена — укажи `\"animation\": \"none\"`."
            return """
            Сделай кастомный набор курсоров macOS для приложения Pointe по теме: «\(themeLine)».

            ## Главные правила дизайна
            1. **Форма — сам предмет.** Если тема — это конкретный объект, животное, лапка, растение, еда, цветок, гриб или оружие, основной курсор `arrow.png` должен целиком быть этим предметом, аккуратно наклонённым вверх-влево (~30–40°), чтобы его естественный верхний-левый кончик служил точкой клика. Не рисуй стандартный треугольник с приклеенными деталями. Обычную геометрическую стрелку делай только если тема — чистый материал или абстрактный стиль (стекло, титан, монохром).
            2. **Естественный материал.** Используй правдоподобный материал темы (например, мягкий матовый мех и бархатистые подушечки для кроличьей лапки, дерево, бумагу, стекло, металл). Не превращай мягкие или органические объекты в фарфор или глянцевый пластик, если это не указано в теме.
            3. **Анатомия и `pointingHand.png`.** Выполни `pointingHand.png` из того же объекта и материала. Для лапки животного рисуй аккуратную стилизованную лапку с **4 пальцами** (1 вытянутый кликающий + 3 подогнутых), а не человеческую ладонь с 5 пальцами и большим пальцем.
            4. **Читаемость в 22–24 pt, освещение и контрастная обводка.** Чёткий, лаконичный силуэт, 2–3 основных цвета + 1 акцент, мягкое освещение сверху слева (для `arrow`, `pointingHand` и `iBeam`). **Критическое исключение — освещение `wait.png`:** рисуй `wait.png` со **строго равномерным мягким фронтальным/осесимметричным освещением** — **без** направленного света сверху слева, **без** запечённого одностороннего блика/серпа и **без** одностороннего градиента тени (допустим только симметричный рельеф от центра или по всей окружности). Pointe вращает `wait.png` на 360° и сам накладывает неподвижный источник света сверху слева, чтобы блик и тень не крутились вместе с диском. **Обязательно подбирай внешний контур под яркость спрайта:** тёмным курсорам (тёмно-зелёный, чёрный, синий, индиго) давай чёткую светлую/золотую кромку, чтобы они не сливались с тёмной темой; светлым и пастельным (белый, лёд, стекло, крем) — аккуратный тёмный контур, чтобы они читались на белом фоне.
            5. **Три оптических размера (по желанию).** Для `1×` (обычный 24 pt) избегай мелкой детализации (иголок, тонкой гравировки) — делай крупные выразительные формы. При желании положи в ZIP отдельные варианты: `1x/` (упрощённые `160×160`), корень или `2x/` (основные сбалансированные `256×256`), `4x/` (высокодетализированные `384×384`–`512×512`) — либо с суффиксами `_1x.png` / `_4x.png`.

            ## Формат результата (ZIP-архив)
            Собери и отдай один файл `.zip` (например, `cursor-pack.zip`) со следующими файлами в корне:
            - `arrow.png` — основной курсор (`256×256` RGBA PNG, прозрачный фон, наклон вверх-влево, кончик клика сверху слева).
            - `pointingHand.png` — курсор наведения (`256×256` RGBA PNG, прозрачный фон, один чёткий вытянутый кончик сверху).
            - `iBeam.png` — тонкий вертикальный курсор ввода текста (`256×256` RGBA PNG, прозрачный фон, по центру).
            - `wait.png` — радиально-симметричный круглый индикатор ожидания (`256×256` RGBA PNG, прозрачный фон, строго по центру для плавного вращения на 360°; **строго равномерное фронтальное/осесимметричное освещение без запечённого одностороннего блика или тени** — неподвижный свет сверху слева Pointe добавит сам).
            - `manifest.json` — метаданные в UTF-8 JSON (см. шаблон ниже).
            - *(Необязательно: `openHand.png`, `closedHand.png`, `resizeH.png`, `resizeV.png`, `crosshair.png` — если их нет, Pointe автоматически достроит их в палитре пака.)*

            > **Если этот ИИ умеет рисовать только одну картинку (без создания ZIP):** сгенерируй один квадратный PNG `1024×1024` со **свободной сеткой 2×2** на 100% прозрачном (или идеально ровном однотонном) фоне без линий, рамок, подписей и шахматки, с отступом минимум 14% вокруг каждой иконки:
            > - сверху слева: `arrow`
            > - сверху справа: `pointingHand`
            > - снизу слева: `iBeam`
            > - снизу справа: `wait` (строго по центру, равномерное фронтальное освещение без запечённого одностороннего блика)
            > Такой PNG можно загрузить в Pointe напрямую или положить в ZIP как `sheet.png`.

            ## Шаблон `manifest.json`
            ```json
            {
              "name": "Короткое название (до 48 символов)",
              "summary": "Короткое описание (до 120 символов)",
              "animation": "\(animationExample)",
              "hotSpots": {
                "arrow": [0.20, 0.16],
                "pointingHand": [0.46, 0.12]
              }
            }
            ```
            - `hotSpots` — координаты точного кончика клика в долях от `0.0` до `1.0` (`[x, y]`, от левого верхнего угла конкретного PNG). Для `iBeam` и `wait` центр подставится автоматически.
            - \(animationHint)
              `softBreathe` (мех/плюш/органика/матовый), `petalDrift` (цветы/листья/перья), `floatingSpores` (грибы/лес/магия), `starTwinkle` (звёзды/космос/золото), `edgeGlow` (оригами/бумага/неон), `rgbSpectrum` (киберпанк/RGB), `glassCaustic` (стекло/вода/лёд), `prismRefract` (кристаллы/аврора), `bladeGlint` (клинки/сталь/хром), `calmGlow` (спокойное свечение), `none` (статичный).

            ## Проверка перед выдачей
            - Фон у каждого спрайта полностью прозрачный (нет шахматки, рамок, текста, линий сетки и теней на пол).
            - В архиве есть все 4 обязательных PNG, ни один курсор не обрезан по краям, отступ ~10–14%.
            - У `arrow` и `pointingHand` координаты в `hotSpots` точно попадают на кончик, а у `wait` — ровная круглая симметрия и равномерное освещение без запечённого одностороннего блика/тени.
            """

        default:
            let themeLine = trimmedTheme.isEmpty
                ? "[DESCRIBE YOUR THEME, e.g.: fluffy rabbit paw]"
                : trimmedTheme
            let animationExample = animated ? "softBreathe" : "none"
            let animationHint = animated
                ? "Pick `animation` strictly matching the material (no glossy sheen on matte/fur subjects):"
                : "Animation is turned off — set `\"animation\": \"none\"`."
            return """
            Create a custom macOS cursor pack for the Pointe app on the theme: "\(themeLine)".

            ## Core Design Rules
            1. **Shape = the object itself.** Whenever the theme is a concrete object, animal, paw, plant, food, flower, mushroom, or weapon, `arrow.png` must BE that sculpted object tilted up-left (~30–40°), using its natural upper-left tip as the click point. Do not draw a generic plain triangle with themed bits stuck onto it. Use a sleek geometric arrow only for pure materials or abstract styles (glass, titanium, monochrome).
            2. **Natural material.** Keep the authentic tactile material of the theme (e.g., soft matte fur and velvety pads for a rabbit paw, wood, paper, glass, metal). Do not turn soft or organic objects into porcelain or glossy plastic unless requested.
            3. **Anatomy & `pointingHand.png`.** Craft `pointingHand.png` from the exact same object and material. For an animal paw, draw a clean stylized **4-toe paw** (1 extended clicking toe + 3 tucked toes), not a 5-finger human hand with a thumb.
            4. **Legible at 22–24 pt, lighting & adaptive contour.** Crisp, balanced silhouette, 2–3 core colors + 1 accent, soft top-left studio lighting (for `arrow`, `pointingHand`, and `iBeam`). **Critical exception — lighting for `wait.png`:** render `wait.png` with **strictly even, flat-front / radially symmetric lighting** — **no** directional top-left key light, **no** baked one-sided specular crescent/highlight, and **no** one-sided shadow gradient (only symmetric radial shading/beveling from the center). Pointe rotates `wait.png` a full 360° and applies a stationary top-left light source in screen space so the light never spins with the disc. **Match the outer contour to the sprite's brightness:** dark cursors (forest green, navy, charcoal, black) need a crisp light/white/gold edge rim so they never disappear on dark mode; light or pastel cursors (white, ice, glass, cream) need a crisp dark outer contour so they stay legible on pure white pages.
            5. **Three optical sizes (optional).** For `1×` (standard 24 pt), avoid tiny busy details (fine needles, hairline filigree) and use bold chunky shapes. Optionally include dedicated size tiers in the ZIP: `1x/` (bold simplified `160×160`), root or `2x/` (balanced `256×256`), and `4x/` (richly detailed `384×384`–`512×512`) — or suffix filenames with `_1x.png` / `_4x.png`.

            ## Deliverable Format (ZIP Archive)
            Package and return a single `.zip` file (e.g., `cursor-pack.zip`) with these files at the root:
            - `arrow.png` — primary cursor (`256×256` RGBA PNG, transparent background, angled up-left, click tip at the upper-left).
            - `pointingHand.png` — link/pointing cursor (`256×256` RGBA PNG, transparent background, one clear extended click tip at the top).
            - `iBeam.png` — slender vertical text cursor (`256×256` RGBA PNG, transparent background, centered).
            - `wait.png` — radially symmetrical circular loading emblem (`256×256` RGBA PNG, transparent background, strictly centered for smooth 360° rotation; **even front/radial lighting with no baked one-sided highlight or shadow** — Pointe adds the stationary top-left light source itself).
            - `manifest.json` — UTF-8 JSON metadata (template below; write `name` and `summary` in \(language.englishName)).
            - *(Optional: `openHand.png`, `closedHand.png`, `resizeH.png`, `resizeV.png`, `crosshair.png` — if omitted, Pointe synthesizes them in the pack palette.)*

            > **If this AI can only output a single image (no ZIP export):** generate one square `1024×1024` PNG arranged in a **clean 2×2 grid** on a 100% transparent (or perfectly flat solid) background with no lines, borders, labels, or checkerboard, and at least 14% empty margin around every icon:
            > - top-left: `arrow`
            > - top-right: `pointingHand`
            > - bottom-left: `iBeam`
            > - bottom-right: `wait` (strictly centered, even radial lighting with no baked one-sided highlight)
            > You can upload that PNG straight into Pointe or place it inside the ZIP as `sheet.png`.

            ## `manifest.json` Template
            ```json
            {
              "name": "Short pack name (<= 48 chars)",
              "summary": "Short summary (<= 120 chars)",
              "animation": "\(animationExample)",
              "hotSpots": {
                "arrow": [0.20, 0.16],
                "pointingHand": [0.46, 0.12]
              }
            }
            ```
            - `hotSpots` — exact click tip coordinates normalized to `0.0...1.0` (`[x, y]`, measured from the top-left corner of that PNG). `iBeam` and `wait` default to center automatically.
            - \(animationHint)
              `softBreathe` (fur/plush/organic/matte), `petalDrift` (flowers/leaves/feathers), `floatingSpores` (mushrooms/forest/magic), `starTwinkle` (stars/space/gold), `edgeGlow` (origami/paper/neon), `rgbSpectrum` (cyberpunk/RGB), `glassCaustic` (glass/water/ice), `prismRefract` (crystals/aurora), `bladeGlint` (blades/steel/chrome), `calmGlow` (quiet subtle glow), `none` (static).

            ## Pre-Export Self-Check
            - Every sprite has a 100% transparent background (no checkerboard, borders, text, grid lines, or cast floor shadows).
            - All 4 required PNGs are present, nothing is clipped at edges, with ~10–14% margin.
            - `arrow` and `pointingHand` `hotSpots` accurately hit the visible click tip, and `wait` is cleanly centered with even, non-directional lighting (no baked one-sided glint or shadow).
            """
        }
    }

    // MARK: - Import Entry Points

    /// Imports a cursor pack from a local `.zip` archive, an unzipped directory, or a 2×2 sprite sheet image.
    public static func importPack(
        from url: URL,
        fallbackName: String? = nil,
        defaultAnimated: Bool = true
    ) throws -> CursorPack {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
        } catch {
            throw CursorPackImportError.fileUnreadable
        }

        let stemFallback = preferredFallbackName(explicit: fallbackName, fileURL: url)

        if values.isDirectory == true {
            let entries = try readDirectoryEntries(at: url)
            return try importEntries(entries, fallbackName: stemFallback, defaultAnimated: defaultAnimated)
        }

        let ext = url.pathExtension.lowercased()
        if ext == "zip" {
            if let size = values.fileSize, size > maxArchiveBytes {
                throw CursorPackImportError.fileTooLarge(maxMegabytes: maxArchiveBytes / (1024 * 1024))
            }
            let data: Data
            do {
                data = try Data(contentsOf: url, options: .mappedIfSafe)
            } catch {
                throw CursorPackImportError.fileUnreadable
            }
            return try importZipData(data, fallbackName: stemFallback, defaultAnimated: defaultAnimated)
        }

        if supportedImageExtensions.contains(ext) {
            if let size = values.fileSize, size > maxEntryUncompressedBytes {
                throw CursorPackImportError.fileTooLarge(maxMegabytes: maxEntryUncompressedBytes / (1024 * 1024))
            }
            let data: Data
            do {
                data = try Data(contentsOf: url, options: .mappedIfSafe)
            } catch {
                throw CursorPackImportError.fileUnreadable
            }
            return try importSpriteSheetData(data, fallbackName: stemFallback, defaultAnimated: defaultAnimated)
        }

        throw CursorPackImportError.unsupportedFormat
    }

    /// Safely inspects and unpacks a `.zip` archive in memory and builds a validated v2 raster `CursorPack`.
    public static func importZipData(
        _ data: Data,
        fallbackName: String? = nil,
        defaultAnimated: Bool = true
    ) throws -> CursorPack {
        guard data.count <= maxArchiveBytes else {
            throw CursorPackImportError.fileTooLarge(maxMegabytes: maxArchiveBytes / (1024 * 1024))
        }
        let entries = try SafeZipReader.extractRelevantEntries(from: data)
        return try importEntries(entries, fallbackName: fallbackName, defaultAnimated: defaultAnimated)
    }

    /// Imports a standalone square 2×2 sprite sheet image (TL=arrow, TR=pointingHand, BL=iBeam, BR=wait).
    public static func importSpriteSheetData(
        _ data: Data,
        fallbackName: String? = nil,
        defaultAnimated: Bool = true
    ) throws -> CursorPack {
        guard data.count <= maxEntryUncompressedBytes else {
            throw CursorPackImportError.fileTooLarge(maxMegabytes: maxEntryUncompressedBytes / (1024 * 1024))
        }
        return try buildPackFromSpriteSheet(
            data,
            manifest: nil,
            fallbackName: fallbackName,
            defaultAnimated: defaultAnimated
        )
    }

    // MARK: - Entry Assembly

    private static func importEntries(
        _ rawEntries: [String: Data],
        fallbackName: String?,
        defaultAnimated: Bool
    ) throws -> CursorPack {
        var cleaned: [String: Data] = [:]
        for (path, data) in rawEntries {
            let parts = path.split(separator: "/").map(String.init)
            guard !parts.isEmpty else { continue }
            if parts[0] == "__MACOSX" { continue }
            if parts.contains(where: { $0.hasPrefix(".") }) { continue }
            if parts.last?.lowercased() == "thumbs.db" { continue }
            cleaned[parts.joined(separator: "/")] = data
        }

        let entries = unwrapSingleRootFolder(cleaned)
        let manifest = try parseManifestIfPresent(in: entries)

        var imagesByRole: [CursorPackRole: Data] = [:]
        var images1xByRole: [CursorPackRole: Data] = [:]
        var images4xByRole: [CursorPackRole: Data] = [:]
        var matchedPriority: [CursorPackRole: Int] = [:] // lower is better (0 = root exact, 1 = subfolder, 2 = suffix)
        var allImages: [(path: String, data: Data)] = []

        for path in entries.keys.sorted() {
            guard let data = entries[path] else { continue }
            let url = URL(fileURLWithPath: path)
            let ext = url.pathExtension.lowercased()
            guard supportedImageExtensions.contains(ext) else { continue }
            let components = path.split(separator: "/").map(String.init)
            guard components.count <= 2 else { continue }
            allImages.append((path, data))

            let folderLower = components.count == 2 ? components[0].lowercased() : ""
            let isSubfolder = components.count == 2
            let rawStem = url.deletingPathExtension().lastPathComponent
            let (tierTag, cleanStem) = splitOpticalTier(folder: folderLower, stem: rawStem)

            if let (role, matchRank) = matchRole(forStem: cleanStem) {
                switch tierTag {
                case .standard:
                    if images1xByRole[role] == nil { images1xByRole[role] = data }
                case .giant:
                    if images4xByRole[role] == nil { images4xByRole[role] = data }
                case .large, nil:
                    let priority = (isSubfolder && tierTag == nil ? 10 : (tierTag == .large ? 2 : 0)) + matchRank
                    if matchedPriority[role].map({ priority < $0 }) ?? true {
                        imagesByRole[role] = data
                        matchedPriority[role] = priority
                    }
                }
            }
        }

        // If a user uploaded only `1x/` sprites without root/2x sprites, promote them to the base role map.
        if imagesByRole.isEmpty && !images1xByRole.isEmpty {
            imagesByRole = images1xByRole
            images1xByRole.removeAll()
        }

        let missingRequired = CursorPackRole.requiredRoles.filter { imagesByRole[$0] == nil }
        if missingRequired.isEmpty {
            var pack = try buildPackFromIndividualImages(
                imagesByRole,
                manifest: manifest,
                fallbackName: fallbackName,
                defaultAnimated: defaultAnimated
            )
            pack = attachOptionalOpticalVariants(
                to: pack,
                images1x: images1xByRole,
                images4x: images4xByRole,
                animated: pack.animated
            )
            return pack
        }

        // If no individual required roles matched (or a dedicated sheet.* file is present alongside zero
        // required matches), try interpreting the sheet image as a 2×2 sprite sheet.
        if imagesByRole.isEmpty {
            if let sheetData = findSpriteSheetImage(in: allImages) {
                return try buildPackFromSpriteSheet(
                    sheetData,
                    manifest: manifest,
                    fallbackName: fallbackName,
                    defaultAnimated: defaultAnimated
                )
            }
        } else if let explicitSheet = findExplicitSpriteSheetImage(in: allImages),
                  CursorPackRole.requiredRoles.allSatisfy({ imagesByRole[$0] == nil })
        {
            return try buildPackFromSpriteSheet(
                explicitSheet,
                manifest: manifest,
                fallbackName: fallbackName,
                defaultAnimated: defaultAnimated
            )
        }

        throw CursorPackImportError.missingRequiredRoles(missingRequired)
    }

    private static func buildPackFromIndividualImages(
        _ imagesByRole: [CursorPackRole: Data],
        manifest: ExternalManifest?,
        fallbackName: String?,
        defaultAnimated: Bool
    ) throws -> CursorPack {
        let animationConfig = resolveAnimation(manifest: manifest, defaultAnimated: defaultAnimated)
        let provisionalPalette = mergePalette(explicit: manifest?.palette, fallback: defaultProvisionalPalette)

        var normalizedHotSpots: [CursorPackRole: CursorPoint2D] = [:]
        if let rawHotSpots = manifest?.hotSpots {
            for (role, rawPoint) in rawHotSpots {
                guard let imageData = imagesByRole[role],
                      let dims = CursorSpriteSheetProcessor.imageDimensions(of: imageData)
                else { continue }
                if let normalized = rawPoint.normalized(width: dims.width, height: dims.height) {
                    normalizedHotSpots[role] = normalized
                }
            }
        }

        let processed: ProcessedImportedGlyphs
        do {
            processed = try CursorSpriteSheetProcessor.processIndividualImages(
                imagesByRole,
                provisionalPalette: provisionalPalette,
                hotSpotOverrides: normalizedHotSpots,
                logicalSizeOverrides: manifest?.sizes ?? [:],
                primaryAnimationPreset: animationConfig.preset,
                animated: animationConfig.animated,
                sparkMotes: animationConfig.sparkMotes
            )
        } catch CursorSpriteSheetError.invalidQuadrant(let role) {
            throw CursorPackImportError.invalidImage(role)
        } catch CursorSpriteSheetError.opaqueBackground {
            throw CursorPackImportError.opaqueBackground(nil)
        } catch CursorSpriteSheetError.invalidImageData {
            throw CursorPackImportError.invalidImage(nil)
        }

        let finalPalette = mergePalette(explicit: manifest?.palette, fallback: processed.refinedPalette)
        return try finalizePack(
            glyphs: processed.glyphs,
            palette: finalPalette,
            sampledInkColors: processed.sampledInkColors,
            manifest: manifest,
            fallbackName: fallbackName,
            animated: animationConfig.animated
        )
    }

    private static func buildPackFromSpriteSheet(
        _ sheetData: Data,
        manifest: ExternalManifest?,
        fallbackName: String?,
        defaultAnimated: Bool
    ) throws -> CursorPack {
        let animationConfig = resolveAnimation(manifest: manifest, defaultAnimated: defaultAnimated)
        let provisionalPalette = mergePalette(explicit: manifest?.palette, fallback: defaultProvisionalPalette)

        let processed: ProcessedSpriteSheet
        do {
            processed = try CursorSpriteSheetProcessor.process(
                sheetPNG: sheetData,
                provisionalPalette: provisionalPalette,
                animated: animationConfig.animated,
                sparkMotes: animationConfig.sparkMotes
            )
        } catch CursorSpriteSheetError.opaqueBackground {
            throw CursorPackImportError.opaqueBackground(nil)
        } catch CursorSpriteSheetError.invalidQuadrant(let role) {
            throw CursorPackImportError.invalidImage(role)
        } catch CursorSpriteSheetError.invalidImageData {
            throw CursorPackImportError.invalidImage(nil)
        }

        let styledGlyphs: [CursorGlyphRecipe] = processed.glyphs.map { glyph in
            var updated = glyph
            if let overrideSize = manifest?.sizes[glyph.role], overrideSize.isFinite {
                let clamped = min(CursorPackValidator.canvasRange.upperBound, max(CursorPackValidator.canvasRange.lowerBound, overrideSize))
                let ratio = glyph.width > 0 ? clamped / glyph.width : 1.0
                updated.width = clamped
                updated.height = clamped
                updated.hotSpotX *= ratio
                updated.hotSpotY *= ratio
            }
            if let rawPoint = manifest?.hotSpots[glyph.role],
               let normalized = rawPoint.normalized(width: CursorSpriteSheetProcessor.normalizedGlyphPixelSize, height: CursorSpriteSheetProcessor.normalizedGlyphPixelSize),
               let pngData = glyph.raster?.pngData
            {
                let baseline = CursorPoint2D(x: updated.hotSpotX, y: updated.hotSpotY)
                let snapped = CursorSpriteSheetProcessor.snapHotSpot(
                    normalizedX: normalized.x,
                    normalizedY: normalized.y,
                    inGlyphPNG: pngData,
                    logicalSize: updated.width,
                    fallback: baseline
                )
                updated.hotSpotX = snapped.x
                updated.hotSpotY = snapped.y
            }
            if var raster = updated.raster {
                if !animationConfig.animated || animationConfig.preset == .none {
                    raster.animationPreset = .none
                    raster.sparkMotes = false
                } else {
                    switch glyph.role {
                    case .arrow, .pointingHand:
                        raster.animationPreset = animationConfig.preset
                        raster.sparkMotes = glyph.role == .arrow && animationConfig.sparkMotes
                    case .iBeam:
                        raster.animationPreset = .calmGlow
                        raster.sparkMotes = false
                    case .wait:
                        raster.animationPreset = .spinAndPulse
                        raster.sparkMotes = false
                    case .openHand, .closedHand, .resizeH, .resizeV, .crosshair:
                        raster.animationPreset = .none
                        raster.sparkMotes = false
                    }
                }
                updated.raster = raster
            }
            return updated
        }

        let finalPalette = mergePalette(explicit: manifest?.palette, fallback: processed.refinedPalette)
        return try finalizePack(
            glyphs: styledGlyphs,
            palette: finalPalette,
            sampledInkColors: processed.sampledInkColors,
            manifest: manifest,
            fallbackName: fallbackName,
            animated: animationConfig.animated
        )
    }

    private static func finalizePack(
        glyphs: [CursorGlyphRecipe],
        palette: CursorPackPalette,
        sampledInkColors: [String],
        manifest: ExternalManifest?,
        fallbackName: String?,
        animated: Bool
    ) throws -> CursorPack {
        let resolvedName: String = {
            if let manifestName = manifest?.name?.trimmingCharacters(in: .whitespacesAndNewlines), !manifestName.isEmpty {
                return String(manifestName.prefix(CursorPackValidator.maxNameLength))
            }
            if let fallback = fallbackName?.trimmingCharacters(in: .whitespacesAndNewlines), !fallback.isEmpty {
                return String(fallback.prefix(CursorPackValidator.maxNameLength))
            }
            return L("import.fallback.name")
        }()

        let resolvedSummary: String = {
            if let manifestSummary = manifest?.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !manifestSummary.isEmpty {
                return String(manifestSummary.prefix(CursorPackValidator.maxSummaryLength))
            }
            return L("import.fallback.summary")
        }()

        let pack = CursorPack(
            schemaVersion: CursorPack.rasterSchemaVersion,
            id: "custom.\(UUID().uuidString.lowercased())",
            name: resolvedName,
            summary: resolvedSummary,
            source: .generated(prompt: resolvedName, createdAt: Date()),
            palette: palette,
            animated: animated,
            frameCount: animated ? 24 : 1,
            fps: 24,
            glyphs: glyphs,
            sampledInkColors: sampledInkColors
        )

        do {
            return try CursorPackValidator.validateAndNormalize(pack)
        } catch {
            throw CursorPackImportError.invalidPack
        }
    }

    // MARK: - Helpers

    private static func preferredFallbackName(explicit: String?, fileURL: URL) -> String? {
        if let explicit = explicit?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        let stem = fileURL.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stem.isEmpty ? nil : stem
    }

    private static func unwrapSingleRootFolder(_ entries: [String: Data]) -> [String: Data] {
        var current = entries
        while !current.isEmpty {
            let splitKeys = current.keys.map { $0.split(separator: "/").map(String.init) }
            guard splitKeys.allSatisfy({ $0.count >= 2 }),
                  let first = splitKeys.first?.first,
                  splitKeys.allSatisfy({ $0.first == first })
            else {
                break
            }
            var unwrapped: [String: Data] = [:]
            for (key, value) in current {
                let parts = key.split(separator: "/").dropFirst().map(String.init)
                unwrapped[parts.joined(separator: "/")] = value
            }
            current = unwrapped
        }
        return current
    }

    private static func resolveAnimation(
        manifest: ExternalManifest?,
        defaultAnimated: Bool
    ) -> (animated: Bool, preset: CursorRasterAnimationPreset, sparkMotes: Bool) {
        if manifest?.animated == false {
            return (false, .none, false)
        }
        if let preset = manifest?.animationPreset {
            if preset == .none {
                return (false, .none, false)
            }
            let shouldAnimate = manifest?.animated ?? true
            return (shouldAnimate, shouldAnimate ? preset : .none, shouldAnimate && (manifest?.sparkMotes ?? false))
        }
        if !defaultAnimated && manifest?.animated != true {
            return (false, .none, false)
        }
        return (true, .softBreathe, manifest?.sparkMotes ?? false)
    }

    private static func mergePalette(
        explicit: PartialPalette?,
        fallback: CursorPackPalette
    ) -> CursorPackPalette {
        CursorPackPalette(
            primary: validHex(explicit?.primary) ?? fallback.primary,
            secondary: validHex(explicit?.secondary) ?? fallback.secondary,
            accent: validHex(explicit?.accent) ?? fallback.accent,
            outline: validHex(explicit?.outline) ?? fallback.outline,
            glow: validHex(explicit?.glow) ?? fallback.glow
        )
    }

    private static func validHex(_ candidate: String?) -> String? {
        guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
              CursorRGBA.parseHex(trimmed) != nil
        else {
            return nil
        }
        return trimmed
    }

    private static let roleAliases: [(alias: String, role: CursorPackRole)] = [
        ("pointing_hand", .pointingHand),
        ("pointing-hand", .pointingHand),
        ("pointinghand", .pointingHand),
        ("pointer_hand", .pointingHand),
        ("closed_hand", .closedHand),
        ("closed-hand", .closedHand),
        ("closedhand", .closedHand),
        ("open_hand", .openHand),
        ("open-hand", .openHand),
        ("openhand", .openHand),
        ("crosshair", .crosshair),
        ("grabbing", .closedHand),
        ("resize_h", .resizeH),
        ("resize-h", .resizeH),
        ("resizeh", .resizeH),
        ("resize_v", .resizeV),
        ("resize-v", .resizeV),
        ("resizev", .resizeV),
        ("ew_resize", .resizeH),
        ("ns_resize", .resizeV),
        ("col_resize", .resizeH),
        ("row_resize", .resizeV),
        ("left_ptr", .arrow),
        ("progress", .wait),
        ("loading", .wait),
        ("spinner", .wait),
        ("pointer", .arrow),
        ("default", .arrow),
        ("normal", .arrow),
        ("i_beam", .iBeam),
        ("i-beam", .iBeam),
        ("ibeam", .iBeam),
        ("arrow", .arrow),
        ("watch", .wait),
        ("cross", .crosshair),
        ("hand", .pointingHand),
        ("link", .pointingHand),
        ("text", .iBeam),
        ("beam", .iBeam),
        ("wait", .wait),
        ("busy", .wait),
        ("grab", .openHand),
    ]

    private static func matchRole(forStem stem: String) -> (CursorPackRole, Int)? {
        let lower = stem.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for (alias, role) in roleAliases {
            if lower == alias || lower == "cursor_\(alias)" || lower == "cursor-\(alias)" {
                return (role, 0)
            }
        }
        for (alias, role) in roleAliases {
            if lower.hasSuffix("_\(alias)") || lower.hasSuffix("-\(alias)") || lower.hasSuffix(" \(alias)") {
                return (role, 1)
            }
        }
        return nil
    }

    private static func splitOpticalTier(folder: String, stem: String) -> (CursorSizeTier?, String) {
        let lowerStem = stem.lowercased()
        let suffixes: [(String, CursorSizeTier)] = [
            ("_1x", .standard), ("-1x", .standard), ("@1x", .standard),
            ("_2x", .large), ("-2x", .large), ("@2x", .large),
            ("_4x", .giant), ("-4x", .giant), ("@4x", .giant),
        ]
        for (suffix, tier) in suffixes where lowerStem.hasSuffix(suffix) {
            return (tier, String(stem.dropLast(suffix.count)))
        }
        switch folder {
        case "1x": return (.standard, stem)
        case "2x": return (.large, stem)
        case "4x": return (.giant, stem)
        default: return (nil, stem)
        }
    }

    private static func attachOptionalOpticalVariants(
        to pack: CursorPack,
        images1x: [CursorPackRole: Data],
        images4x: [CursorPackRole: Data],
        animated: Bool
    ) -> CursorPack {
        guard !images1x.isEmpty || !images4x.isEmpty else { return pack }

        func processSubset(_ subset: [CursorPackRole: Data]) -> [CursorPackRole: CursorGlyphRecipe] {
            guard !subset.isEmpty else { return [:] }
            var padded = subset
            for required in CursorPackRole.requiredRoles where padded[required] == nil {
                if let basePNG = pack.glyph(for: required)?.raster?.pngData {
                    padded[required] = basePNG
                }
            }
            guard let result = try? CursorSpriteSheetProcessor.processIndividualImages(
                padded,
                provisionalPalette: pack.palette,
                hotSpotOverrides: [:],
                logicalSizeOverrides: [:],
                primaryAnimationPreset: .none,
                animated: false,
                sparkMotes: false
            ) else {
                return [:]
            }
            return Dictionary(
                uniqueKeysWithValues: result.glyphs
                    .filter { subset[$0.role] != nil }
                    .map { ($0.role, $0) }
            )
        }

        let byRole1x = processSubset(images1x)
        let byRole4x = processSubset(images4x)

        var updated = pack
        updated.glyphs = pack.glyphs.map { glyph in
            guard var raster = glyph.raster else { return glyph }
            var next = glyph
            if let g1 = byRole1x[glyph.role], let png1 = g1.raster?.pngData {
                raster.pngData1x = png1
                next.hotSpot1x = CursorPoint2D(x: g1.hotSpotX, y: g1.hotSpotY)
            }
            if let g4 = byRole4x[glyph.role], let png4 = g4.raster?.pngData {
                raster.pngData4x = png4
                next.hotSpot4x = CursorPoint2D(x: g4.hotSpotX, y: g4.hotSpotY)
            }
            raster.animationPreset = animated ? raster.animationPreset : .none
            next.raster = raster
            return next
        }
        return (try? CursorPackValidator.validateAndNormalize(updated)) ?? pack
    }

    private static func findExplicitSpriteSheetImage(in images: [(path: String, data: Data)]) -> Data? {
        let sheetStems: Set<String> = ["sheet", "spritesheet", "sprite_sheet", "sprite-sheet", "cursors", "cursor_sheet", "cursor-sheet", "grid"]
        for (path, data) in images {
            let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent.lowercased()
            if sheetStems.contains(stem) {
                return data
            }
        }
        return nil
    }

    private static func findSpriteSheetImage(in images: [(path: String, data: Data)]) -> Data? {
        if let explicit = findExplicitSpriteSheetImage(in: images) {
            return explicit
        }
        if images.count == 1 {
            return images[0].data
        }
        return nil
    }

    private static func readDirectoryEntries(at root: URL) throws -> [String: Data] {
        let fm = FileManager.default
        let resolvedRoot = root.resolvingSymlinksInPath()
        var entries: [String: Data] = [:]
        var totalBytes = 0
        var entryCount = 0

        func scan(_ dir: URL, prefix: String, depth: Int) throws {
            guard depth <= 2 else { return }
            let items: [URL]
            do {
                items = try fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
                    options: []
                )
            } catch {
                throw CursorPackImportError.fileUnreadable
            }
            for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = item.lastPathComponent
                if name.hasPrefix(".") || name == "__MACOSX" { continue }
                let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
                if vals?.isSymbolicLink == true {
                    continue
                }
                let relative = prefix.isEmpty ? name : "\(prefix)/\(name)"
                if vals?.isDirectory == true {
                    try scan(item, prefix: relative, depth: depth + 1)
                } else {
                    entryCount += 1
                    guard entryCount <= maxArchiveEntries else {
                        throw CursorPackImportError.unsafeArchiveEntry
                    }
                    let ext = item.pathExtension.lowercased()
                    guard ext == "json" || supportedImageExtensions.contains(ext) else { continue }
                    let resolvedItem = item.resolvingSymlinksInPath()
                    guard resolvedItem.path.hasPrefix(resolvedRoot.path + "/") else {
                        throw CursorPackImportError.unsafeArchiveEntry
                    }
                    if let size = vals?.fileSize, size > maxEntryUncompressedBytes {
                        throw CursorPackImportError.fileTooLarge(maxMegabytes: maxEntryUncompressedBytes / (1024 * 1024))
                    }
                    let data: Data
                    do {
                        data = try Data(contentsOf: item, options: .mappedIfSafe)
                    } catch {
                        throw CursorPackImportError.fileUnreadable
                    }
                    guard data.count <= maxEntryUncompressedBytes else {
                        throw CursorPackImportError.fileTooLarge(maxMegabytes: maxEntryUncompressedBytes / (1024 * 1024))
                    }
                    totalBytes += data.count
                    guard totalBytes <= maxTotalUncompressedBytes else {
                        throw CursorPackImportError.unsafeArchiveEntry
                    }
                    entries[relative] = data
                }
            }
        }

        try scan(root, prefix: "", depth: 0)
        return entries
    }

    // MARK: - Manifest Parsing

    private struct PartialPalette {
        let primary: String?
        let secondary: String?
        let accent: String?
        let outline: String?
        let glow: String?
    }

    private struct RawHotSpot {
        let x: Double
        let y: Double

        func normalized(width: Int, height: Int) -> CursorPoint2D? {
            guard x.isFinite, y.isFinite, x >= 0, y >= 0, width > 0, height > 0 else {
                return nil
            }
            if x <= 1.0 && y <= 1.0 {
                return CursorPoint2D(x: x, y: y)
            }
            let w = Double(width)
            let h = Double(height)
            guard x <= w && y <= h else { return nil }
            return CursorPoint2D(x: x / w, y: y / h)
        }
    }

    private struct ExternalManifest {
        let name: String?
        let summary: String?
        let animated: Bool?
        let animationPreset: CursorRasterAnimationPreset?
        let sparkMotes: Bool?
        let palette: PartialPalette?
        let hotSpots: [CursorPackRole: RawHotSpot]
        let sizes: [CursorPackRole: Double]
    }

    private static func parseManifestIfPresent(in entries: [String: Data]) throws -> ExternalManifest? {
        let candidateNames = ["manifest.json", "cursor-pack.json", "pack.json"]
        var manifestData: Data?
        for target in candidateNames {
            if let match = entries.first(where: { $0.key.lowercased() == target })?.value {
                manifestData = match
                break
            }
        }
        guard var raw = manifestData else { return nil }

        // Strip UTF-8 BOM if present.
        if raw.count >= 3 {
            let i0 = raw.startIndex
            let i1 = raw.index(after: i0)
            let i2 = raw.index(after: i1)
            if raw[i0] == 0xEF && raw[i1] == 0xBB && raw[i2] == 0xBF {
                raw = Data(raw.dropFirst(3))
            }
        }

        guard let object = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            throw CursorPackImportError.invalidManifest
        }

        let name = object["name"] as? String
        let summary = object["summary"] as? String ?? object["description"] as? String
        let animated = object["animated"] as? Bool
        let sparkMotes = object["sparkMotes"] as? Bool ?? object["spark_motes"] as? Bool

        let animationString = (object["animation"] as? String)
            ?? (object["animationStyle"] as? String)
            ?? (object["animationPreset"] as? String)
            ?? (object["animation_style"] as? String)
        let animationPreset = animationString.flatMap(parseAnimationPreset)

        let palette: PartialPalette? = (object["palette"] as? [String: Any]).map { dict in
            PartialPalette(
                primary: dict["primary"] as? String,
                secondary: dict["secondary"] as? String,
                accent: dict["accent"] as? String,
                outline: dict["outline"] as? String,
                glow: dict["glow"] as? String
            )
        }

        var hotSpots: [CursorPackRole: RawHotSpot] = [:]
        if let rawMap = (object["hotSpots"] as? [String: Any]) ?? (object["hotspots"] as? [String: Any]) ?? (object["hot_spots"] as? [String: Any]) {
            for (key, value) in rawMap {
                guard let (role, _) = matchRole(forStem: key) else { continue }
                if let pair = value as? [Any], pair.count == 2,
                   let x = (pair[0] as? NSNumber)?.doubleValue,
                   let y = (pair[1] as? NSNumber)?.doubleValue
                {
                    hotSpots[role] = RawHotSpot(x: x, y: y)
                } else if let dict = value as? [String: Any],
                          let x = (dict["x"] as? NSNumber)?.doubleValue,
                          let y = (dict["y"] as? NSNumber)?.doubleValue
                {
                    hotSpots[role] = RawHotSpot(x: x, y: y)
                }
            }
        }

        var sizes: [CursorPackRole: Double] = [:]
        if let rawSizes = object["sizes"] as? [String: Any] {
            for (key, value) in rawSizes {
                guard let (role, _) = matchRole(forStem: key),
                      let number = value as? NSNumber
                else { continue }
                sizes[role] = number.doubleValue
            }
        }

        return ExternalManifest(
            name: name,
            summary: summary,
            animated: animated,
            animationPreset: animationPreset,
            sparkMotes: sparkMotes,
            palette: palette,
            hotSpots: hotSpots,
            sizes: sizes
        )
    }

    private static func parseAnimationPreset(_ raw: String) -> CursorRasterAnimationPreset? {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
        return supportedAnimationPresets.first { $0.rawValue.lowercased() == normalized }
    }
}

// MARK: - In-Memory Safe ZIP Reader (STORE & DEFLATE via zlib)

private enum SafeZipReader {
    private static let eocdSignature: UInt32 = 0x06054b50
    private static let centralHeaderSignature: UInt32 = 0x02014b50
    private static let localHeaderSignature: UInt32 = 0x04034b50
    private static let relevantExtensions: Set<String> = ["json", "png", "jpg", "jpeg", "webp"]

    static func extractRelevantEntries(from rawData: Data) throws -> [String: Data] {
        let data = rawData.startIndex == 0 ? rawData : Data(rawData)
        guard data.count >= 22 else {
            throw CursorPackImportError.invalidArchive
        }

        let eocdOffset = try findEOCDOffset(in: data)
        let diskNumber = readUInt16(data, at: eocdOffset + 4)
        let cdStartDisk = readUInt16(data, at: eocdOffset + 6)
        let entryCountDisk = readUInt16(data, at: eocdOffset + 8)
        let entryCountTotal = readUInt16(data, at: eocdOffset + 10)
        let cdSize = readUInt32(data, at: eocdOffset + 12)
        let cdOffset = readUInt32(data, at: eocdOffset + 16)

        if diskNumber == 0xFFFF || cdStartDisk == 0xFFFF || entryCountTotal == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF {
            throw CursorPackImportError.unsupportedArchiveFeature
        }
        guard diskNumber == 0, cdStartDisk == 0, entryCountDisk == entryCountTotal else {
            throw CursorPackImportError.unsupportedArchiveFeature
        }
        guard Int(entryCountTotal) <= CursorPackExternalImporter.maxArchiveEntries else {
            throw CursorPackImportError.unsafeArchiveEntry
        }

        let cdStart = Int(cdOffset)
        let cdEnd = cdStart + Int(cdSize)
        guard cdStart >= 0, cdEnd <= eocdOffset else {
            throw CursorPackImportError.invalidArchive
        }

        var cursor = cdStart
        var totalUncompressed = 0
        var results: [String: Data] = [:]

        for _ in 0..<Int(entryCountTotal) {
            guard cursor + 46 <= cdEnd,
                  readUInt32(data, at: cursor) == centralHeaderSignature
            else {
                throw CursorPackImportError.invalidArchive
            }

            let versionMadeBy = readUInt16(data, at: cursor + 4)
            let flags = readUInt16(data, at: cursor + 8)
            let method = readUInt16(data, at: cursor + 10)
            let expectedCRC = readUInt32(data, at: cursor + 16)
            let compressedSize = Int(readUInt32(data, at: cursor + 20))
            let uncompressedSize = Int(readUInt32(data, at: cursor + 24))
            let nameLen = Int(readUInt16(data, at: cursor + 28))
            let extraLen = Int(readUInt16(data, at: cursor + 30))
            let commentLen = Int(readUInt16(data, at: cursor + 32))
            let externalAttributes = readUInt32(data, at: cursor + 38)
            let localHeaderOffset = Int(readUInt32(data, at: cursor + 42))

            let nameStart = cursor + 46
            let nextCursor = nameStart + nameLen + extraLen + commentLen
            guard nextCursor <= cdEnd else {
                throw CursorPackImportError.invalidArchive
            }
            defer { cursor = nextCursor }

            let nameData = data.subdata(in: nameStart..<(nameStart + nameLen))
            let rawName: String
            if (flags & 0x0800) != 0 {
                guard let utf8 = String(data: nameData, encoding: .utf8) else {
                    throw CursorPackImportError.invalidArchive
                }
                rawName = utf8
            } else {
                rawName = String(data: nameData, encoding: .utf8)
                    ?? String(data: nameData, encoding: .macOSRoman)
                    ?? String(data: nameData, encoding: .isoLatin1)
                    ?? ""
            }

            if rawName.contains("\0") || rawName.hasPrefix("/") || rawName.hasPrefix("\\") {
                throw CursorPackImportError.unsafeArchiveEntry
            }
            let normalizedName = rawName.replacingOccurrences(of: "\\", with: "/")
            let isDirectory = normalizedName.hasSuffix("/")
            let parts = normalizedName.split(separator: "/").map(String.init)
            if parts.contains("..") {
                throw CursorPackImportError.unsafeArchiveEntry
            }

            let hostOS = versionMadeBy >> 8
            let unixFileType = (externalAttributes >> 16) & 0xF000
            if (hostOS == 3 || hostOS == 19) && unixFileType == 0xA000 {
                throw CursorPackImportError.unsafeArchiveEntry
            }

            if isDirectory || parts.isEmpty {
                continue
            }
            if parts[0] == "__MACOSX" || parts.contains(where: { $0.hasPrefix(".") }) {
                continue
            }

            let safePath = parts.joined(separator: "/")
            let ext = URL(fileURLWithPath: safePath).pathExtension.lowercased()
            guard relevantExtensions.contains(ext) else {
                continue
            }

            if (flags & 0x0001) != 0 {
                throw CursorPackImportError.unsupportedArchiveFeature
            }
            if compressedSize == 0xFFFFFFFF || uncompressedSize == 0xFFFFFFFF || localHeaderOffset == 0xFFFFFFFF {
                throw CursorPackImportError.unsupportedArchiveFeature
            }
            guard uncompressedSize >= 0,
                  uncompressedSize <= CursorPackExternalImporter.maxEntryUncompressedBytes
            else {
                throw CursorPackImportError.unsafeArchiveEntry
            }
            totalUncompressed += uncompressedSize
            guard totalUncompressed <= CursorPackExternalImporter.maxTotalUncompressedBytes else {
                throw CursorPackImportError.unsafeArchiveEntry
            }

            guard localHeaderOffset >= 0,
                  localHeaderOffset + 30 <= cdStart,
                  readUInt32(data, at: localHeaderOffset) == localHeaderSignature
            else {
                throw CursorPackImportError.invalidArchive
            }
            let localNameLen = Int(readUInt16(data, at: localHeaderOffset + 26))
            let localExtraLen = Int(readUInt16(data, at: localHeaderOffset + 28))
            let payloadStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let payloadEnd = payloadStart + compressedSize
            guard payloadStart >= localHeaderOffset + 30, payloadEnd <= cdStart else {
                throw CursorPackImportError.invalidArchive
            }

            let payload = data.subdata(in: payloadStart..<payloadEnd)
            let inflated: Data
            switch method {
            case 0:
                guard compressedSize == uncompressedSize else {
                    throw CursorPackImportError.invalidArchive
                }
                inflated = payload
            case 8:
                inflated = try inflateRawDeflate(payload, expectedSize: uncompressedSize)
            default:
                throw CursorPackImportError.unsupportedArchiveFeature
            }

            guard computeCRC32(inflated) == expectedCRC else {
                throw CursorPackImportError.invalidArchive
            }
            results[safePath] = inflated
        }

        return results
    }

    private static func findEOCDOffset(in data: Data) throws -> Int {
        let minOffset = max(0, data.count - 22 - 65_535)
        var offset = data.count - 22
        while offset >= minOffset {
            if readUInt32(data, at: offset) == eocdSignature {
                let commentLen = Int(readUInt16(data, at: offset + 20))
                if offset + 22 + commentLen == data.count {
                    return offset
                }
            }
            offset -= 1
        }
        throw CursorPackImportError.invalidArchive
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 {
            return Data()
        }
        var output = Data(count: expectedSize)
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            throw CursorPackImportError.invalidArchive
        }
        defer { inflateEnd(&stream) }

        var status: Int32 = Z_OK
        compressed.withUnsafeBytes { srcRaw in
            output.withUnsafeMutableBytes { dstRaw in
                guard let srcBase = srcRaw.bindMemory(to: Bytef.self).baseAddress,
                      let dstBase = dstRaw.bindMemory(to: Bytef.self).baseAddress
                else {
                    status = Z_DATA_ERROR
                    return
                }
                stream.next_in = UnsafeMutablePointer(mutating: srcBase)
                stream.avail_in = uInt(compressed.count)
                stream.next_out = dstBase
                stream.avail_out = uInt(expectedSize)
                status = inflate(&stream, Z_FINISH)
            }
        }

        if status == Z_BUF_ERROR && stream.avail_out == 0 {
            throw CursorPackImportError.unsafeArchiveEntry
        }
        guard status == Z_STREAM_END, Int(stream.total_out) == expectedSize else {
            throw CursorPackImportError.invalidArchive
        }
        return output
    }

    private static func computeCRC32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return UInt32(zlib.crc32(0, base, uInt(data.count)))
        }
    }
}
