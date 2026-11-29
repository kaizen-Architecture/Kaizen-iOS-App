import SwiftUI

@MainActor
@Observable
public final class AIStudioStore {
    public var targetUrl: String = "https://example-manga.com"
    public var scraperName: String = "CustomMangaSource"
    public var testQuery: String = "one piece"
    public var generatedLuaCode: String = ""
    public var isAnalyzing: Bool = false
    public var isTesting: Bool = false
    public var isDeploying: Bool = false
    public var isCleaningUp: Bool = false
    public var testResult: ScraperTestResult?
    public var testStatusMessage: String?
    public var errorMessage: String?
    public var isDeployed: Bool = false
    public var uploadedForTest: Bool = false
    public var repairIteration: Int = 0

    public init() {}

    /// Deriva un nombre seguro de scraper a partir de la URL introducida.
    public func syncScraperNameFromURL() {
        guard let url = URL(string: targetUrl.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host else { return }
        let cleaned = host
            .replacingOccurrences(of: "www.", with: "")
            .split(separator: ".")
            .first
            .map(String.init) ?? "CustomSource"
        let alnum = cleaned.filter { $0.isLetter || $0.isNumber }
        if !alnum.isEmpty {
            scraperName = alnum.prefix(1).uppercased() + alnum.dropFirst()
        }
    }

    /// Genera un scraper Lua conforme al contrato global de `kaizen-mangal v1.2+`
    /// (`SearchManga`, `MangaChapters`, `ChapterPages`, `Http.client()` + fallback lazy `Headless.browser()`).
    public func analyzeAndGenerate(isEn: Bool) async {
        isAnalyzing = true
        errorMessage = nil
        testStatusMessage = nil
        testResult = nil
        isDeployed = false
        repairIteration = 0
        defer { isAnalyzing = false }

        syncScraperNameFromURL()
        let base = targetUrl.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        generatedLuaCode = Self.buildKaizenMangalTemplate(baseURL: base, forceHeadlessFallback: false)
        testStatusMessage = isEn
            ? "Generated kaizen-mangal v1.2+ Lua contract template. Ready to test on Kaizen."
            : "Plantilla Lua generada con contrato kaizen-mangal v1.2+. Lista para probar en Kaizen."
    }

    /// Bucle de autorreparación usando el diagnóstico estructurado devuelto por `sources.testScraper`.
    public func repairFromLastTest(isEn: Bool) async {
        guard let result = testResult, !result.success else { return }
        isAnalyzing = true
        errorMessage = nil
        defer { isAnalyzing = false }

        repairIteration += 1
        let base = targetUrl.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let joinedLogs = (result.logs + [result.errorKey ?? "", result.errorDetail ?? ""]).joined(separator: "\n").lowercased()
        let needsHeadless = joinedLogs.contains("403") || joinedLogs.contains("503") || joinedLogs.contains("cloudflare") || joinedLogs.contains("empty")

        let headerComment = """
        -- Auto-repair iteration #\(repairIteration)
        -- Previous failed phase: \(result.failedPhase ?? "unknown") (\(result.errorKey ?? "error"))
        -- Detail: \((result.errorDetail ?? "none").replacingOccurrences(of: "\n", with: " "))
        """
        generatedLuaCode = headerComment + "\n" + Self.buildKaizenMangalTemplate(baseURL: base, forceHeadlessFallback: needsHeadless)
        testStatusMessage = isEn
            ? "Applied AI repair #\(repairIteration) for phase '\(result.failedPhase ?? "unknown")'. Re-run Live Test to verify."
            : "Reparación IA #\(repairIteration) aplicada para la fase '\(result.failedPhase ?? "desconocida")'. Vuelve a probar en el servidor."
    }

    /// Flujo real contra el servidor Kaizen: `sources.upload` -> `sources.testScraper`.
    public func uploadAndTestOnServer(apiClient: KaizenAPIClient, session: UserSession?, isEn: Bool) async {
        guard let session else {
            errorMessage = isEn ? "No active Kaizen session." : "No hay sesión activa de Kaizen."
            return
        }
        let name = scraperName.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = testQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !generatedLuaCode.isEmpty else { return }

        isTesting = true
        errorMessage = nil
        testStatusMessage = nil
        defer { isTesting = false }

        do {
            try await apiClient.uploadLuaScraper(
                serverUrl: session.serverUrl,
                token: session.apiToken,
                name: name,
                content: generatedLuaCode
            )
            uploadedForTest = true

            let result = try await apiClient.testLuaScraper(
                serverUrl: session.serverUrl,
                token: session.apiToken,
                sourceName: name,
                query: query.isEmpty ? "one piece" : query,
                selectedMangaIndex: 0
            )
            testResult = result
            if result.success {
                testStatusMessage = isEn
                    ? "Server test passed (search, chapters & pages verified; \(result.searchResultsCount) matches)."
                    : "Prueba en servidor superada (búsqueda, capítulos y páginas OK; \(result.searchResultsCount) resultados)."
            } else {
                let phase = result.failedPhase ?? "unknown"
                testStatusMessage = isEn
                    ? "Server test failed at phase '\(phase)'. Review logs or run AI Repair."
                    : "La prueba falló en la fase '\(phase)'. Revisa los logs o ejecuta Reparar con IA."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Despliega (sube definitivamente) el scraper en el servidor Kaizen.
    public func deployToServer(apiClient: KaizenAPIClient, session: UserSession?, isEn: Bool) async {
        guard let session else {
            errorMessage = isEn ? "No active Kaizen session." : "No hay sesión activa de Kaizen."
            return
        }
        let name = scraperName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !generatedLuaCode.isEmpty else { return }

        isDeploying = true
        errorMessage = nil
        defer { isDeploying = false }

        do {
            try await apiClient.uploadLuaScraper(
                serverUrl: session.serverUrl,
                token: session.apiToken,
                name: name,
                content: generatedLuaCode
            )
            uploadedForTest = true
            isDeployed = true
            testStatusMessage = isEn
                ? "Scraper '\(name)' deployed to Kaizen server."
                : "Scraper '\(name)' desplegado en el servidor Kaizen."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Limpia el scraper temporal del servidor si se descarta antes de desplegar.
    public func discardAndCleanup(apiClient: KaizenAPIClient, session: UserSession?, isEn: Bool) async {
        if uploadedForTest && !isDeployed, let session {
            let name = scraperName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                isCleaningUp = true
                defer { isCleaningUp = false }
                try? await apiClient.removeLuaScraper(
                    serverUrl: session.serverUrl,
                    token: session.apiToken,
                    name: name
                )
            }
        }
        uploadedForTest = false
        isDeployed = false
        testResult = nil
        testStatusMessage = isEn ? "Draft discarded." : "Borrador descartado."
        generatedLuaCode = ""
    }

    /// Contrato global `kaizen-mangal v1.1+` (alineado con el prompt del gateway e `IA_Scrapper_Prompt.txt`):
    /// - Módulos cargados con `safe_require` (sin `require` no existen `Html`, `Http`, `Headless`...).
    /// - `Http.client()` primario con TLS/HTTP2 impersonation y cookie jar compartido; `Referer` vía `request:header_set`.
    /// - Fallback lazy a `Headless.browser()` ante respuesta no 2xx, cuerpo vacío o reto Cloudflare,
    ///   con `b:sync_cookies()` y `page:close()` protegidos para seguir funcionando en `mangal 4.0.6`.
    /// - Arrays 1-based contiguos mediante `#t + 1`; cada página incluye `index` (obligatorio en el motor).
    public static func buildKaizenMangalTemplate(baseURL: String, forceHeadlessFallback: Bool) -> String {
        let headlessLine = forceHeadlessFallback
            ? "ForceHeadless = true -- Headless prioritized after server 403/503 diagnostics"
            : "ForceHeadless = false -- Primary resilient HTTP client (TLS/HTTP2 impersonation + shared cookie jar)"
        return """
        --------------------------------------
        -- Kaizen Core (kaizen-mangal v1.1+) Lua Scraper
        -- @url \(baseURL)
        -- @author Kaizen AI
        --------------------------------------

        ----- IMPORTS -----
        local function safe_require(module)
            local ok, res = pcall(require, module)
            if ok then return res end
            return nil
        end

        Html = safe_require("html")
        Http = safe_require("http")
        HttpUtil = safe_require("http_util")
        Headless = safe_require("headless")
        Time = safe_require("time")
        --- END IMPORTS ---

        ----- VARIABLES -----
        Client = Http and Http.client()
        Base = "\(baseURL)"
        Delay = 2
        Browser = nil
        \(headlessLine)

        local function getBrowser()
            if Browser then return Browser end
            if Headless and Headless.browser then
                local ok, b = pcall(function() return Headless.browser() end)
                if ok and b then
                    Browser = b
                    return Browser
                end
            end
            return nil
        end
        --- END VARIABLES ---

        ----- HELPERS -----
        function trim(s)
            if not s then return "" end
            return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
        end

        function Reverse(t)
            local n = #t
            local i = 1
            while i < n do
                t[i], t[n] = t[n], t[i]
                i = i + 1
                n = n - 1
            end
            return t
        end

        function safe_attr(elem, attr)
            if not elem then return nil end
            local val = elem:attr(attr)
            if val and val ~= "" then return val end
            return nil
        end

        function normalize_url(url)
            if not url or url == "" then return "" end
            if url:sub(1, 2) == "//" then return "https:" .. url end
            if url:sub(1, 1) == "/" then return Base .. url end
            if not url:find("^https?://") then return Base .. "/" .. url end
            return url
        end

        function escape_query(q)
            if HttpUtil and HttpUtil.query_escape then return HttpUtil.query_escape(q) end
            return (string.gsub(q, " ", "+"))
        end

        local function isChallengeOrEmpty(body)
            if not body or body == "" then return true end
            local lower = string.lower(body)
            if lower:find("<title>just a moment...</title>", 1, true) then return true end
            if lower:find("cf-browser-verification", 1, true) then return true end
            if lower:find("_cf_chl_opt", 1, true) then return true end
            return false
        end

        function getBody(url, forceHeadless)
            local body = ""

            -- 1. Resilient HTTP client first (TLS impersonation, shared cookie jar, challenge solving).
            if not forceHeadless and not ForceHeadless and Client and Http then
                local ok, res = pcall(function()
                    local request = Http.request("GET", url)
                    if request.header_set then
                        request:header_set("Referer", Base .. "/")
                    end
                    return Client:do_request(request)
                end)
                local okStatus = ok and res and (res.code == nil or (res.code >= 200 and res.code < 300))
                if okStatus and res.body and not isChallengeOrEmpty(res.body) then
                    return res.body
                end
            end

            -- 2. Lazy Headless fallback for JS-rendered DOM, non-2xx responses or unsolved challenges.
            local b = getBrowser()
            if b and b.page then
                local page = nil
                pcall(function()
                    page = b:page()
                    page:navigate(url)
                    page:waitLoad()
                    if Time and Time.sleep then Time.sleep(Delay) end
                    body = page:html() or ""
                    if b.sync_cookies then
                        pcall(function() b:sync_cookies() end)
                    end
                end)
                if page and page.close then
                    pcall(function() page:close() end)
                end
            end

            return body
        end
        --- END HELPERS ---

        ----- MAIN -----
        function SearchManga(query)
            local body = getBody(Base .. "/?s=" .. escape_query(query))
            if not body or body == "" then return {} end
            local doc = Html.parse(body)

            local mangas = {}
            doc:find(".manga-card, .c-tabs-item__content, .page-item-detail, article"):each(function(_, el)
                local link = el:find("h3 a, h2 a, .title a, a"):first()
                if link then
                    local href = safe_attr(link, "href")
                    local name = trim(safe_attr(link, "title") or link:text())
                    if name == "" then
                        local titleEl = el:find(".title, h2, h3"):first()
                        if titleEl then name = trim(titleEl:text()) end
                    end
                    if href and name ~= "" then
                        mangas[#mangas + 1] = { name = name, url = normalize_url(href) }
                    end
                end
            end)
            return mangas
        end

        function MangaChapters(mangaURL)
            local body = getBody(mangaURL)
            if not body or body == "" then return {} end
            local doc = Html.parse(body)

            local chapters = {}
            doc:find(".wp-manga-chapter a, .chapter-item a, ul.chapters li a"):each(function(_, el)
                local href = safe_attr(el, "href")
                local name = trim(el:text())
                if href and name ~= "" then
                    chapters[#chapters + 1] = { name = name, url = normalize_url(href) }
                end
            end)
            -- Most sites list newest first; return oldest -> newest.
            Reverse(chapters)
            return chapters
        end

        function ChapterPages(chapterURL)
            local body = getBody(chapterURL)
            if not body or body == "" then return {} end
            local doc = Html.parse(body)

            local pages = {}
            doc:find("img.wp-manga-chapter-img, .page-image img, .reading-content img"):each(function(_, el)
                local src = safe_attr(el, "data-src") or safe_attr(el, "src")
                if src and not src:find("loading") and not src:find("logo") and not src:find("icon") then
                    pages[#pages + 1] = { index = #pages + 1, url = normalize_url(trim(src)) }
                end
            end)
            return pages
        end
        --- END MAIN ---
        """
    }
}

/// AI Studio: Generación, prueba en vivo contra Kaizen y autorreparación de scrapers Lua `kaizen-mangal v1.2+`
public struct AIStudioView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @State private var store = AIStudioStore()
    let apiClient: KaizenAPIClient

    public init(apiClient: KaizenAPIClient) {
        self.apiClient = apiClient
    }

    private var isEn: Bool {
        appState.currentLanguage == "en"
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if !appState.isManagement {
                    ContentUnavailableView(
                        isEn ? "Admin Only" : "Solo Administradores",
                        systemImage: "lock.shield",
                        description: Text(isEn ? "AI Studio is restricted to administrators and managers." : "AI Studio es una herramienta de ingeniería de scrapers restringida a administradores.")
                    )
                } else {
                    mainStudioView
                }
            }
            .navigationTitle("AI Studio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isEn ? "Close" : "Cerrar") {
                        Task {
                            if store.uploadedForTest && !store.isDeployed {
                                await store.discardAndCleanup(apiClient: apiClient, session: appState.session, isEn: isEn)
                            }
                            dismiss()
                        }
                    }
                }
            }
        }
    }

    private var mainStudioView: some View {
        VStack(spacing: 0) {
            // Configuración del scraper (URL, nombre y consulta de prueba)
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    TextField("https://sitio-manga.com", text: $store.targetUrl)
                        .textFieldStyle(.plain)
                        .padding(10)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    Button {
                        Task { await store.analyzeAndGenerate(isEn: isEn) }
                    } label: {
                        HStack(spacing: 4) {
                            if store.isAnalyzing {
                                ProgressView().tint(.black)
                            } else {
                                Image(systemName: "sparkles")
                                Text(isEn ? "Generate" : "Generar")
                                    .fontWeight(.semibold)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.cyan, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(.black)
                    }
                    .disabled(store.isAnalyzing || store.targetUrl.isEmpty)
                }

                HStack(spacing: 8) {
                    TextField(isEn ? "Scraper name" : "Nombre scraper", text: $store.scraperName)
                        .textFieldStyle(.plain)
                        .font(.caption)
                        .padding(8)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    TextField(isEn ? "Test query (e.g. one piece)" : "Consulta test (ej. one piece)", text: $store.testQuery)
                        .textFieldStyle(.plain)
                        .font(.caption)
                        .padding(8)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
            }
            .padding(.horizontal)
            .padding(.top, 12)
            .padding(.bottom, 8)

            // Badge de contrato Kaizen Core v1.2+
            HStack {
                Label(
                    isEn ? "kaizen-mangal v1.2+ Contract (Http + Lazy Headless)" : "Contrato kaizen-mangal v1.2+ (Http + Headless Lazy)",
                    systemImage: "cpu.fill"
                )
                .font(.caption2.weight(.medium))
                .foregroundStyle(.green)
                Spacer()
            }
            .padding(.horizontal)
            .padding(.bottom, 8)

            // Editor de código Lua
            ZStack {
                Color.black

                if store.generatedLuaCode.isEmpty {
                    ContentUnavailableView(
                        isEn ? "No Code Generated" : "Sin código generado",
                        systemImage: "curlybraces",
                        description: Text(
                            isEn
                                ? "Enter a manga site URL to generate a kaizen-mangal v1.2+ Lua scraper and validate it live against your Kaizen server."
                                : "Introduce una URL para generar un scraper Lua kaizen-mangal v1.2+ y validarlo en vivo contra tu servidor Kaizen."
                        )
                    )
                } else {
                    TextEditor(text: $store.generatedLuaCode)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Color.green.opacity(0.95))
                        .scrollContentBackground(.hidden)
                        .background(Color.white.opacity(0.03))
                        .padding(.horizontal, 10)
                }
            }

            // Diagnóstico / Logs del test en servidor
            if let error = store.errorMessage {
                Text(error)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                    .padding(.horizontal)
                    .padding(.vertical, 6)
            }

            if let msg = store.testStatusMessage {
                Text(msg)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(store.testResult?.success == false ? .orange : .cyan)
                    .padding(.horizontal)
                    .padding(.top, 6)
            }

            if let result = store.testResult, !result.logs.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        if let detail = result.errorDetail, !detail.isEmpty {
                            Text("[\(result.failedPhase ?? "error")] \(detail)")
                                .font(.caption2.monospaced().weight(.bold))
                                .foregroundStyle(.orange)
                        }
                        ForEach(Array(result.logs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                .frame(maxHeight: 96)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal)
                .padding(.top, 4)
            }

            // Botones de acción
            if !store.generatedLuaCode.isEmpty {
                HStack(spacing: 10) {
                    Button {
                        Task {
                            await store.uploadAndTestOnServer(
                                apiClient: apiClient,
                                session: appState.session,
                                isEn: isEn
                            )
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if store.isTesting {
                                ProgressView().scaleEffect(0.75).tint(.white)
                            } else {
                                Image(systemName: "play.fill")
                            }
                            Text(store.isTesting ? (isEn ? "Testing..." : "Probando...") : (isEn ? "Live Test" : "Probar en Kaizen"))
                        }
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.white.opacity(0.12), in: Capsule())
                        .foregroundStyle(.white)
                    }
                    .disabled(store.isTesting || store.isDeploying)

                    if store.testResult?.success == false {
                        Button {
                            Task { await store.repairFromLastTest(isEn: isEn) }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "wrench.and.sparkles.fill")
                                Text(isEn ? "AI Repair" : "Reparar IA")
                            }
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 11)
                            .background(Color.orange.opacity(0.25), in: Capsule())
                            .foregroundStyle(.orange)
                        }
                        .disabled(store.isAnalyzing || store.isTesting)
                    }

                    Button {
                        Task {
                            await store.deployToServer(
                                apiClient: apiClient,
                                session: appState.session,
                                isEn: isEn
                            )
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if store.isDeploying {
                                ProgressView().scaleEffect(0.75).tint(.black)
                            } else {
                                Image(systemName: store.isDeployed ? "checkmark.circle.fill" : "cloud.fill")
                            }
                            Text(store.isDeployed ? (isEn ? "Deployed" : "Desplegado") : (isEn ? "Deploy" : "Desplegar"))
                        }
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.cyan, in: Capsule())
                        .foregroundStyle(.black)
                    }
                    .disabled(store.isTesting || store.isDeploying)
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
                .background(Color.black.opacity(0.9))
            }
        }
    }
}
