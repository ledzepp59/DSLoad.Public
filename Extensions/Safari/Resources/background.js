// Clic droit « Envoyer vers le NAS » (macOS) : sur un lien, une sélection ou la page, avec un
// sous-menu par NAS. Confirmation affichée dans la page et sur le bouton de l'extension.
"use strict";

const t = (key) => browser.i18n.getMessage(key);
let building = Promise.resolve();

/// (Re)crée les menus. Appelé à chaque chargement du script d'arrière-plan : Safari le
/// décharge souvent, et les menus créés à l'installation seule pouvaient disparaître.
function createMenus() {
    if (!browser.contextMenus) return Promise.resolve(); // Safari iOS : pas de menu contextuel.
    // Les reconstructions s'enchaînent : deux à la fois créeraient des identifiants en double.
    building = building.catch(() => {}).then(async () => {
        let nasList = [];
        let defaultNAS = "";
        try {
            const config = await DSLoad.native({ action: "config" });
            nasList = config?.nas ?? [];
            defaultNAS = config?.defaultNAS ?? "";
        } catch {
            // App injoignable : menu simple, l'envoi passera par le NAS par défaut.
        }
        await browser.contextMenus.removeAll();
        const groups = [
            { id: "link", contexts: ["link"], title: t("menu_link") },
            { id: "selection", contexts: ["selection"], title: t("menu_selection") },
            { id: "page", contexts: ["page"], title: t("menu_page") },
        ];
        for (const group of groups) {
            if (nasList.length <= 1) {
                browser.contextMenus.create({ id: `dsload|${group.id}|`, title: group.title, contexts: group.contexts });
                continue;
            }
            browser.contextMenus.create({ id: `dsload|${group.id}`, title: group.title, contexts: group.contexts });
            // NAS par défaut en premier, marqué d'une étoile.
            const ordered = [...nasList].sort((a, b) => (b.id === defaultNAS) - (a.id === defaultNAS));
            for (const nas of ordered) {
                browser.contextMenus.create({
                    id: `dsload|${group.id}|${nas.id}`,
                    parentId: `dsload|${group.id}`,
                    title: nas.id === defaultNAS ? `${nas.name} ★` : nas.name,
                    contexts: group.contexts,
                });
            }
        }
    });
    return building;
}

createMenus();
browser.runtime.onInstalled.addListener(createMenus);
browser.runtime.onStartup?.addListener(createMenus);

async function flash(tabId, ok) {
    try {
        await browser.action.setBadgeBackgroundColor({ color: ok ? "#34C759" : "#FF9500", tabId });
        await browser.action.setBadgeText({ text: ok ? "✓" : "…", tabId });
        setTimeout(() => browser.action.setBadgeText({ text: "", tabId }), 4000);
    } catch {
        // Badges indisponibles : sans importance.
    }
}

/// Petite bulle en bas à droite de la page : « ✓ Envoyé à NAS3 », ou la raison de l'échec.
async function toast(tabId, message, tone) {
    if (tabId === undefined) return;
    try {
        await browser.scripting.executeScript({
            target: { tabId },
            args: [message, tone],
            func: (text, kind) => {
                const old = document.getElementById("dsload-toast");
                if (old) old.remove();
                const box = document.createElement("div");
                box.id = "dsload-toast";
                box.textContent = text;
                const colors = { success: "#34C759", warning: "#FF9500", error: "#FF3B30", info: "#0A84FF" };
                Object.assign(box.style, {
                    position: "fixed", right: "20px", bottom: "20px", zIndex: "2147483647",
                    maxWidth: "380px", padding: "12px 16px", borderRadius: "14px",
                    font: "13px -apple-system, BlinkMacSystemFont, sans-serif", color: "#fff",
                    background: "rgba(28,28,30,0.92)", backdropFilter: "blur(20px)",
                    WebkitBackdropFilter: "blur(20px)", boxShadow: "0 8px 30px rgba(0,0,0,0.3)",
                    borderLeft: `4px solid ${colors[kind] ?? colors.info}`,
                    transition: "opacity .3s, transform .3s", opacity: "0", transform: "translateY(8px)",
                });
                document.documentElement.appendChild(box);
                requestAnimationFrame(() => { box.style.opacity = "1"; box.style.transform = "none"; });
                setTimeout(() => { box.style.opacity = "0"; setTimeout(() => box.remove(), 300); }, kind === "success" ? 2500 : 6000);
            },
        });
    } catch {
        // Page protégée (réglages, App Store…) : le badge suffit.
    }
}

async function send(urls, tab, nasID) {
    if (!urls.length) {
        await toast(tab?.id, t("toast_none"), "warning");
        return;
    }
    await toast(tab?.id, t("toast_sending"), "info");
    try {
        const response = await DSLoad.native({ action: "send", urls, nas: nasID || null, title: tab?.title ?? null });
        const ok = response?.status === "sent" || response?.status === "handedOff";
        await flash(tab?.id, ok);
        await toast(tab?.id, `${ok ? "✓ " : ""}${response?.message ?? ""}`, ok ? "success" : "warning");
    } catch (error) {
        console.error("DSLoad", error);
        await flash(tab?.id, false);
        await toast(tab?.id, t("toast_error"), "error");
    }
}

async function pageLinks(tabId) {
    const [result] = await browser.scripting.executeScript({
        target: { tabId },
        func: () => {
            const links = new Set();
            document.querySelectorAll("a[href]").forEach((a) => links.add(a.href));
            const text = document.body ? document.body.innerText : "";
            (text.match(/\b(?:https?|ftps?|magnet|ed2k):[^\s<>"'`|]+/gi) || []).forEach((l) => links.add(l.replace(/[.,;:!?)\]]+$/, "")));
            return [...links];
        },
    });
    return (result?.result ?? []).filter((url) => DSLoad.isSupported(url) && DSLoad.isLikelyDownload(url));
}

browser.contextMenus?.onClicked.addListener(async (info, tab) => {
    const [prefix, kind, nasID] = String(info.menuItemId).split("|");
    if (prefix !== "dsload" || nasID === undefined) return;
    switch (kind) {
        case "link":
            await send([info.linkUrl].filter(DSLoad.isSupported), tab, nasID);
            break;
        case "selection":
            await send(DSLoad.linksInText(info.selectionText ?? ""), tab, nasID);
            break;
        case "page":
            if (tab?.id !== undefined) await send(await pageLinks(tab.id), tab, nasID);
            break;
    }
    // Liste des NAS peut-être modifiée dans l'app entre-temps.
    createMenus();
});
