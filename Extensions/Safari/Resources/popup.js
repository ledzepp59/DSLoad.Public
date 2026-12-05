// Fenêtre de l'extension : liste les liens téléchargeables de la page (1fichier, autres
// hébergeurs, liens directs, magnet…), permet d'en cocher et de les envoyer au NAS.
"use strict";

const $ = (id) => document.getElementById(id);
const state = { all: [], checked: new Set(), tab: null, showAll: false };

function kind(url) {
    if (DSLoad.isOneFichier(url)) return { label: "1fichier", className: "badge-1f", rank: 0 };
    if (url.startsWith("magnet:")) return { label: "magnet", className: "badge-magnet", rank: 2 };
    if (DSLoad.isFileHost(url)) return { label: "hébergeur", className: "badge-host", rank: 1 };
    if (DSLoad.isLikelyDownload(url)) return { label: "direct", className: "badge-direct", rank: 3 };
    return { label: "", className: "", rank: 9 };
}

function displayName(url) {
    try {
        if (url.startsWith("magnet:")) {
            const name = new URLSearchParams(url.slice(url.indexOf("?") + 1)).get("dn");
            return name || "Lien magnet";
        }
        const parsed = new URL(url);
        // Les hébergeurs ajoutent souvent « .html » au nom du fichier (ex. Album.zip.html).
        const last = decodeURIComponent(parsed.pathname.split("/").filter(Boolean).pop() || "").replace(/\.html?$/i, "");
        if (DSLoad.isOneFichier(url)) return parsed.search ? `1fichier ${parsed.search.slice(1).split("&")[0]}` : url;
        return last || parsed.hostname;
    } catch {
        return url;
    }
}

function visibleLinks() {
    return state.all.filter((url) => state.showAll || DSLoad.isLikelyDownload(url));
}

function render() {
    const list = $("links");
    list.replaceChildren();
    const links = visibleLinks();
    const downloads = state.all.filter(DSLoad.isLikelyDownload).length;

    $("links-section").hidden = state.all.length === 0;
    $("links-title").textContent = downloads > 0
        ? `${downloads} lien${downloads > 1 ? "s" : ""} de téléchargement`
        : "Aucun lien de téléchargement repéré";

    for (const url of links) {
        const info = kind(url);
        const item = document.createElement("li");
        const label = document.createElement("label");
        const box = document.createElement("input");
        box.type = "checkbox";
        box.checked = state.checked.has(url);
        box.addEventListener("change", () => {
            box.checked ? state.checked.add(url) : state.checked.delete(url);
            updateButtons();
        });
        const text = document.createElement("span");
        text.className = "name";
        text.textContent = displayName(url);
        text.title = url;
        label.append(box, text);
        if (info.label) {
            const badge = document.createElement("span");
            badge.className = `badge ${info.className}`;
            badge.textContent = info.label;
            label.append(badge);
        }
        item.append(label);
        list.append(item);
    }
    updateButtons();
}

function selectedLinks() {
    const pasted = DSLoad.linksInText($("paste").value);
    return [...new Set([...state.checked, ...pasted])];
}

function updateButtons() {
    const count = selectedLinks().length;
    $("send").disabled = count === 0;
    $("send").textContent = count > 1 ? `Envoyer ${count} liens` : "Envoyer";
    const visible = visibleLinks();
    $("toggle-all").textContent = visible.length && visible.every((u) => state.checked.has(u)) ? "Tout décocher" : "Tout cocher";
}

function setStatus(message, tone = "") {
    const status = $("status");
    status.textContent = message;
    status.className = `status ${tone}`;
    status.hidden = !message;
}

async function collectLinks(tabId) {
    const [result] = await browser.scripting.executeScript({
        target: { tabId },
        func: () => {
            const links = new Set();
            document.querySelectorAll("a[href]").forEach((a) => links.add(a.href));
            const selection = String(window.getSelection() || "");
            const text = (document.body ? document.body.innerText : "") + "\n" + selection;
            (text.match(/\b(?:https?|ftps?|magnet|ed2k):[^\s<>"'`|]+/gi) || [])
                .forEach((l) => links.add(l.replace(/[.,;:!?)\]]+$/, "")));
            return [...links];
        },
    });
    return (result?.result ?? []).filter(DSLoad.isSupported);
}

async function loadConfig() {
    try {
        const config = await DSLoad.native({ action: "config" });
        const select = $("nas");
        select.replaceChildren();
        const nasList = config?.nas ?? [];
        if (nasList.length > 1) {
            for (const nas of nasList) {
                const option = document.createElement("option");
                option.value = nas.id;
                option.textContent = nas.name;
                option.selected = nas.id === config.defaultNAS;
                select.append(option);
            }
            select.hidden = false;
        }
        if (nasList.length === 0 && !config?.viaApp) setStatus("Ouvrez DSLoad pour configurer un NAS.", "warning");
    } catch (error) {
        console.error("DSLoad", error);
    }
}

async function send(urls) {
    if (!urls.length) return;
    $("send").disabled = true;
    $("send-page").disabled = true;
    setStatus("Envoi en cours…");
    try {
        const response = await DSLoad.native({
            action: "send",
            urls,
            nas: $("nas").hidden ? null : $("nas").value,
            title: state.tab?.title ?? null,
        });
        const done = response?.status === "sent" || response?.status === "handedOff";
        setStatus(response?.message ?? "Envoyé.", done ? "success" : "warning");
        if (done) setTimeout(() => window.close(), 1400);
    } catch (error) {
        setStatus(`Erreur : ${error.message ?? error}`, "error");
    } finally {
        $("send-page").disabled = false;
        updateButtons();
    }
}

async function init() {
    loadConfig();
    const [tab] = await browser.tabs.query({ active: true, currentWindow: true });
    state.tab = tab;
    $("send-page").hidden = !tab?.url || !DSLoad.isSupported(tab.url);

    try {
        const links = tab?.id !== undefined ? await collectLinks(tab.id) : [];
        state.all = [...new Set(links)].sort((a, b) => kind(a).rank - kind(b).rank);
        state.all.filter(DSLoad.isLikelyDownload).forEach((url) => state.checked.add(url));
        setStatus(state.all.length ? "" : "Aucun lien sur cette page. Collez-en ci-dessous.");
    } catch {
        setStatus("Cette page ne peut pas être analysée. Collez des liens ci-dessous.");
    }
    render();
}

$("toggle-all").addEventListener("click", () => {
    const visible = visibleLinks();
    const allChecked = visible.every((u) => state.checked.has(u));
    visible.forEach((u) => (allChecked ? state.checked.delete(u) : state.checked.add(u)));
    render();
});
$("show-all").addEventListener("change", (event) => {
    state.showAll = event.target.checked;
    render();
});
$("paste").addEventListener("input", updateButtons);
$("send").addEventListener("click", () => send(selectedLinks()));
$("send-page").addEventListener("click", () => state.tab?.url && send([state.tab.url]));

init();
