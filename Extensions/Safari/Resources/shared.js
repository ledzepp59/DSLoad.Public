// Outils partagés entre la fenêtre de l'extension (popup) et le script d'arrière-plan.
"use strict";

const DSLoad = (() => {
    const ONE_FICHIER_HOSTS = [
        "1fichier.com", "alterupload.com", "cjoint.net", "desfichiers.com", "dfichiers.com",
        "megadl.fr", "mesfichiers.org", "piecejointe.net", "pjointe.com", "tenvoi.com", "dl4free.com",
    ];
    // Autres hébergeurs de fichiers gérés par Download Station (modules d'hébergement).
    const FILE_HOSTS = [
        "uptobox.com", "rapidgator.net", "turbobit.net", "nitroflare.com", "mega.nz", "mediafire.com",
        "gofile.io", "pixeldrain.com", "filefactory.com", "ddownload.com", "katfile.com", "uploaded.net",
        "uloz.to", "dropbox.com", "drive.google.com", "wetransfer.com", "send.cm", "krakenfiles.com",
    ];
    const SCHEMES = ["http:", "https:", "ftp:", "ftps:", "magnet:", "ed2k:"];
    const DOWNLOAD_EXTENSIONS = /\.(zip|rar|7z|r\d\d|\d{3}|tar|gz|tgz|bz2|xz|iso|img|dmg|pkg|exe|msi|apk|ipa|mkv|mp4|avi|m4v|mov|wmv|webm|ts|mp3|flac|m4a|aac|wav|ogg|epub|mobi|pdf|cbz|cbr|torrent|srt|bin|deb|rpm|appimage)(\?|#|$)/i;

    function isOneFichier(url) {
        try {
            const host = new URL(url).hostname.toLowerCase();
            return ONE_FICHIER_HOSTS.some((h) => host === h || host.endsWith("." + h));
        } catch {
            return false;
        }
    }

    function isFileHost(url) {
        try {
            const host = new URL(url).hostname.toLowerCase();
            return FILE_HOSTS.some((h) => host === h || host.endsWith("." + h));
        } catch {
            return false;
        }
    }

    /// Lien probablement téléchargeable : 1fichier et autres hébergeurs, lien direct vers un
    /// fichier (archive, vidéo, image disque…), magnet, ed2k, FTP.
    function isLikelyDownload(url) {
        if (isOneFichier(url) || isFileHost(url)) return true;
        if (/^(magnet|ed2k|ftps?):/i.test(url)) return true;
        try {
            return DOWNLOAD_EXTENSIONS.test(new URL(url).pathname);
        } catch {
            return false;
        }
    }

    function isSupported(url) {
        try {
            return SCHEMES.includes(new URL(url).protocol);
        } catch {
            return false;
        }
    }

    /// Extrait les liens d'un texte libre (même logique que l'app).
    function linksInText(text) {
        const found = text.match(/\b(?:https?|ftps?|magnet|ed2k):[^\s<>"'`|]+/gi) || [];
        return found.map((link) => link.replace(/[.,;:!?)\]]+$/, "")).filter(isSupported);
    }

    async function native(message) {
        // Dans Safari, l'identifiant d'application est ignoré : l'extension parle à son app.
        return browser.runtime.sendNativeMessage("DSLoad", message);
    }

    return { isOneFichier, isFileHost, isLikelyDownload, isSupported, linksInText, native };
})();
