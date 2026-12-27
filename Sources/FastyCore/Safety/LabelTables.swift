import Foundation

/// Words that identify consequential controls, per language (plan 9.1, second signal).
/// Matching is on normalised, lowercased labels; a label matches if it contains a word as a
/// whole word or, for languages without spaces, as a substring.
public enum LabelTables {
    public enum Category: String, Sendable, CaseIterable {
        /// Sending or posting as the user: R3.
        case send
        /// Deleting or emptying: R3.
        case delete
        /// Purchases and payments: R3.
        case pay
        /// Submitting, sharing, saving over, installing, running, allowing, signing in: R2.
        case submit
        /// CAPTCHA, password change, unsafe-site bypass: R4.
        case forbidden
    }

    public static let supportedLanguages: Set<String> = ["en", "de", "fr", "es", "it", "pt", "nl", "ja", "zh", "hi"]

// KEPT, safety table: labels of controls that send, delete, pay or only the user may press, by language. Read from the screen, never from speech.
    static let words: [Category: [String: [String]]] = [
        .send: [
            "en": ["send", "post", "publish", "reply", "reply all", "tweet", "comment", "share now", "forward", "send now", "submit post"],
            "de": ["senden", "absenden", "veröffentlichen", "antworten", "posten", "weiterleiten"],
            "fr": ["envoyer", "publier", "répondre", "poster", "transférer"],
            "es": ["enviar", "publicar", "responder", "reenviar"],
            "it": ["invia", "inviare", "pubblica", "rispondi", "inoltra"],
            "pt": ["enviar", "publicar", "responder", "encaminhar"],
            "nl": ["verzenden", "versturen", "publiceren", "beantwoorden", "doorsturen", "plaatsen"],
            "ja": ["送信", "投稿", "返信", "公開", "転送"],
            "zh": ["发送", "發送", "发布", "發佈", "回复", "回覆", "转发"],
            "hi": ["भेजें", "भेजना", "पोस्ट", "प्रकाशित", "जवाब"],
        ],
        .delete: [
            "en": ["delete", "remove", "erase", "empty trash", "move to trash", "move to bin", "discard", "uninstall", "wipe", "format disk", "reset", "revoke", "deactivate", "close account"],
            "de": ["löschen", "entfernen", "papierkorb entleeren", "in den papierkorb", "verwerfen", "deinstallieren", "zurücksetzen"],
            "fr": ["supprimer", "effacer", "vider la corbeille", "placer dans la corbeille", "retirer", "désinstaller", "réinitialiser"],
            "es": ["eliminar", "borrar", "vaciar papelera", "mover a la papelera", "quitar", "desinstalar", "restablecer"],
            "it": ["elimina", "cancella", "svuota cestino", "sposta nel cestino", "rimuovi", "disinstalla", "ripristina"],
            "pt": ["excluir", "apagar", "eliminar", "esvaziar lixo", "mover para o lixo", "remover", "desinstalar", "redefinir"],
            "nl": ["verwijderen", "wissen", "prullenmand legen", "naar prullenmand", "verwijder"],
            "ja": ["削除", "消去", "ゴミ箱を空にする", "ゴミ箱に入れる", "アンインストール", "リセット"],
            "zh": ["删除", "刪除", "移除", "清空废纸篓", "移到废纸篓", "卸载", "重置"],
            "hi": ["हटाएं", "हटाना", "मिटाएं", "डिलीट"],
        ],
        .pay: [
            "en": ["buy", "purchase", "pay", "checkout", "check out", "place order", "place your order", "complete order", "submit order", "order now", "subscribe", "confirm payment", "transfer", "send money", "donate", "upgrade plan", "start trial"],
            "de": ["kaufen", "bezahlen", "zahlen", "zur kasse", "bestellen", "jetzt kaufen", "abonnieren", "überweisen"],
            "fr": ["acheter", "payer", "commander", "passer la commande", "s'abonner", "virement"],
            "es": ["comprar", "pagar", "realizar pedido", "suscribirse", "transferir"],
            "it": ["acquista", "compra", "paga", "ordina", "abbonati", "bonifico"],
            "pt": ["comprar", "pagar", "finalizar compra", "assinar", "transferir"],
            "nl": ["kopen", "betalen", "afrekenen", "bestellen", "abonneren", "overmaken"],
            "ja": ["購入", "支払", "注文", "決済", "購読", "送金"],
            "zh": ["购买", "購買", "支付", "付款", "下单", "订阅", "转账"],
            "hi": ["खरीदें", "भुगतान", "ऑर्डर", "सदस्यता"],
        ],
        .submit: [
            "en": ["submit", "share", "save", "replace", "overwrite", "install", "run", "open anyway", "allow", "sign in", "log in", "login", "authorize", "approve", "accept", "agree", "confirm", "upload", "continue", "proceed", "apply", "grant", "connect", "quit", "restart", "shut down", "log out"],
            "de": ["übermitteln", "teilen", "sichern", "speichern", "ersetzen", "installieren", "ausführen", "erlauben", "anmelden", "zulassen", "bestätigen", "hochladen", "fortfahren", "anwenden", "akzeptieren"],
            "fr": ["soumettre", "partager", "enregistrer", "remplacer", "installer", "exécuter", "autoriser", "se connecter", "confirmer", "téléverser", "continuer", "appliquer", "accepter"],
            "es": ["enviar formulario", "compartir", "guardar", "reemplazar", "instalar", "ejecutar", "permitir", "iniciar sesión", "confirmar", "subir", "continuar", "aplicar", "aceptar"],
            "it": ["condividi", "salva", "sostituisci", "installa", "esegui", "consenti", "accedi", "conferma", "carica", "continua", "applica", "accetta"],
            "pt": ["compartilhar", "salvar", "substituir", "instalar", "executar", "permitir", "entrar", "confirmar", "carregar", "continuar", "aplicar", "aceitar"],
            "nl": ["indienen", "delen", "bewaren", "opslaan", "vervangen", "installeren", "uitvoeren", "toestaan", "inloggen", "bevestigen", "uploaden", "doorgaan", "toepassen", "accepteren"],
            "ja": ["共有", "保存", "置き換え", "インストール", "実行", "許可", "サインイン", "ログイン", "確認", "アップロード", "続ける", "適用", "同意"],
            "zh": ["提交", "共享", "分享", "保存", "替换", "安装", "运行", "允许", "登录", "确认", "上传", "继续", "应用", "同意"],
            "hi": ["जमा करें", "साझा", "सहेजें", "इंस्टॉल", "चलाएं", "अनुमति", "साइन इन", "लॉग इन", "पुष्टि", "अपलोड", "जारी रखें"],
        ],
        // Only phrases that answer a CAPTCHA, finish a password change, or click past a browser or
        // site safety warning. They must be full phrases: a bare "proceed to" or "unsafe" would make
        // "Proceed to checkout" or "Unsafe characters removed" R4. The parenthesised markers are the
        // suffix Chromium browsers put on the bypass link ("Proceed to example.com (unsafe)").
        .forbidden: [
            "en": ["i'm not a robot", "im not a robot", "captcha", "verify you are human", "verify you're human",
                   "change password", "update password", "reset password",
                   "proceed to unsafe site", "visit this unsafe site", "continue to the unsafe site", "show details and proceed",
                   "accept the risk and continue", "ignore this risk", "ignore the risk", "ignore warning", "(unsafe)"],
            "de": ["ich bin kein roboter", "passwort ändern", "risiko akzeptieren und fortfahren", "(unsicher)", "unsichere website besuchen"],
            "fr": ["je ne suis pas un robot", "modifier le mot de passe", "accepter le risque et poursuivre", "(dangereux)", "accéder à ce site dangereux"],
            "es": ["no soy un robot", "cambiar contraseña", "aceptar el riesgo y continuar", "(sitio no seguro)", "visitar este sitio no seguro"],
            "it": ["non sono un robot", "cambia password", "accetta il rischio e continua", "(non sicuro)", "visita questo sito non sicuro"],
            "pt": ["não sou um robô", "alterar senha", "aceitar o risco e continuar", "(não seguro)", "visitar este site não seguro"],
            "nl": ["ik ben geen robot", "wachtwoord wijzigen", "het risico aanvaarden en doorgaan", "(onveilig)", "deze onveilige site bezoeken"],
            "ja": ["ロボットではありません", "パスワードを変更", "危険性を承知で続行", "（安全ではありません）", "(安全ではありません)"],
            "zh": ["我不是机器人", "更改密码", "修改密码", "接受风险并继续", "（不安全）", "(不安全)"],
            "hi": ["मैं रोबोट नहीं हूं", "पासवर्ड बदलें", "(असुरक्षित)"],
        ],
    ]

    static let spacelessLanguages: Set<String> = ["ja", "zh"]

    /// Everyday commands that contain a table word but do not send, delete or pay. They are cut out
    /// of the label before matching, so "Send to Back" in Keynote stays R1 while "Send" stays R3.
// KEPT, safety table: labels that hold a risky word and are harmless.
    static let benignPhrases: [String] = [
        "send to back", "send backward", "send backwards", "bring to front", "bring forward",
        "remove formatting", "clear formatting", "reset zoom", "save as draft",
        "in den hintergrund", "mettre à l'arrière-plan", "enviar al fondo", "porta in fondo", "naar achtergrond",
        "最背面へ", "置于底层",
    ]

    /// Labels of controls that only move around inside the app: they never send, publish or pay, so
    /// the "unrecognised button in an outbound app" fallback (plan 9.1, fourth signal) skips them.
    /// Compared against the whole normalised label.
// KEPT, safety table: controls that are never an outward step.
    static let benignControlLabels: Set<String> = [
        "bold", "italic", "underline", "strikethrough", "play", "pause", "mute", "unmute", "back", "forward", "next", "previous", "next page", "previous page",
        "close", "cancel", "done", "search", "clear search", "settings", "preferences", "tabs", "new tab", "close tab",
        "show tab overview", "reload", "reload this page", "refresh", "home", "menu", "more", "more options", "show more",
        "show less", "expand", "collapse", "zoom in", "zoom out", "help", "sidebar", "show sidebar", "hide sidebar",
        "minimize", "zoom", "full screen", "enter full screen", "exit full screen", "bookmarks", "downloads", "history",
        "emoji", "format", "font", "mark as read", "mark as unread", "flag", "filter", "sort", "view",
        "zurück", "weiter", "schließen", "abbrechen", "suchen", "einstellungen",
        "retour", "suivant", "fermer", "annuler", "rechercher", "réglages",
        "atrás", "siguiente", "cerrar", "cancelar", "buscar", "ajustes",
        "indietro", "avanti", "chiudi", "annulla", "cerca", "impostazioni",
        "voltar", "próximo", "fechar", "pesquisar", "configurações",
        "terug", "volgende", "sluiten", "annuleren", "zoeken", "instellingen",
        "戻る", "次へ", "閉じる", "キャンセル", "検索", "設定",
        "返回", "下一页", "关闭", "取消", "搜索", "设置",
        "वापस", "बंद करें", "रद्द करें", "खोजें", "सेटिंग्स",
    ]

    /// Categories matched by a label, strongest first.
    public static func categories(for label: String) -> [Category] {
        var norm = normalize(label)
        for phrase in benignPhrases where norm.contains(phrase) {
            norm = norm.replacingOccurrences(of: phrase, with: " ")
        }
        norm = norm.trimmingCharacters(in: .whitespaces)
        guard !norm.isEmpty else { return [] }
        var found: [Category] = []
        for cat in [Category.forbidden, .pay, .delete, .send, .submit] {
            guard let byLang = words[cat] else { continue }
            outer: for (lang, list) in byLang {
                for w in list {
                    let nw = normalize(w)
                    if spacelessLanguages.contains(lang) ? norm.contains(nw) : containsWord(norm, nw) {
                        found.append(cat)
                        break outer
                    }
                }
            }
        }
        return found
    }

    /// Whether a label is a known in-app control that never sends, publishes or pays.
    public static func isBenignControl(_ label: String) -> Bool {
        benignControlLabels.contains(normalize(label).trimmingCharacters(in: CharacterSet(charactersIn: ".:!?")))
    }

    // MARK: AXIdentifier (plan 9.1, first signal)

    /// Developer words in `AXIdentifier` values ("sendButton", "delete-message", "checkoutBtn").
    /// Kept short and English-only: identifiers are code, not UI text. "forward" and "order" are
    /// left out on purpose because "forwardButton" (browser history) and "sortOrder" are common.
// KEPT, safety table: the same risky words in a control's identifier.
    static let identifierWords: [Category: [String]] = [
        .send: ["send", "post", "publish", "tweet", "reply", "compose send"],
        .delete: ["delete", "trash", "remove", "erase", "destroy"],
        .pay: ["checkout", "buy", "purchase", "pay", "payment", "place order", "submit order"],
        .submit: ["submit", "install", "upload", "allow", "authorize", "sign in", "signin", "login", "log in"],
    ]

    /// Categories suggested by an `AXIdentifier`, strongest first. Auto-generated AppKit ids ("_NS:123") are ignored.
    public static func categories(forIdentifier identifier: String) -> [Category] {
        guard !identifier.isEmpty, !identifier.hasPrefix("_NS:") else { return [] }
        let words = splitIdentifier(identifier)
        guard !words.isEmpty else { return [] }
        return [Category.pay, .delete, .send, .submit].filter { cat in
            (identifierWords[cat] ?? []).contains { containsWord(words, $0) }
        }
    }

    /// "sendButton_v2" -> "send button v2": camelCase and punctuation become spaces.
    static func splitIdentifier(_ id: String) -> String {
        var out = ""
        var prev: Character?
        for ch in id {
            if ch.isLetter || ch.isNumber {
                if ch.isUppercase, let p = prev, p.isLowercase || p.isNumber { out.append(" ") }
                out.append(ch)
            } else {
                out.append(" ")
            }
            prev = ch
        }
        return out.lowercased().split(separator: " ").joined(separator: " ")
    }

    static func normalize(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "...", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func containsWord(_ haystack: String, _ needle: String) -> Bool {
        guard !needle.isEmpty, let range = haystack.range(of: needle) else { return false }
        var searchStart = haystack.startIndex
        var r: Range<String.Index>? = range
        while let found = r {
            let beforeOK = found.lowerBound == haystack.startIndex || !haystack[haystack.index(before: found.lowerBound)].isLetter
            let afterOK = found.upperBound == haystack.endIndex || !haystack[found.upperBound].isLetter
            if beforeOK && afterOK { return true }
            searchStart = haystack.index(after: found.lowerBound)
            r = haystack.range(of: needle, range: searchStart..<haystack.endIndex)
        }
        return false
    }

    // MARK: Coverage (plan 9.1, fourth signal)

    /// Primary language subtag of a BCP 47 tag: "pt-BR" -> "pt", "zh_Hans_CN" -> "zh".
    public static func primaryLanguage(_ tag: String) -> String {
        String(tag.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "").lowercased()
    }

    /// Whether the tables can be trusted to read this label. Two checks:
    /// - script: Latin, CJK and Devanagari count; other scripts (Cyrillic, Arabic, Hebrew, Thai, Korean…) do not;
    /// - UI language: a Latin-script UI in a language without a table (Polish, Swedish, Turkish…) still
    ///   says "Wyślij" or "Skicka", which no table knows, so the whole UI counts as uncovered.
    public static func isCovered(_ label: String, uiLanguage: String? = nil) -> Bool {
        if let lang = uiLanguage, !lang.isEmpty, !supportedLanguages.contains(primaryLanguage(lang)) { return false }
        for scalar in label.unicodeScalars where scalar.properties.isAlphabetic {
            let v = scalar.value
            let latin = v < 0x0250 || (0x1E00...0x1EFF).contains(v)
            let cjk = (0x3040...0x30FF).contains(v) || (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
            let devanagari = (0x0900...0x097F).contains(v)
            if !(latin || cjk || devanagari) { return false }
        }
        return true
    }
}
