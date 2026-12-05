# DSLoad

Application **macOS et iOS/iPadOS** pour envoyer des téléchargements vers
**Download Station** sur des NAS Synology : l'équivalent maison de DSLoad Station, en mieux.

Liens 1fichier, autres hébergeurs, liens directs (`.zip`, `.mkv`, `.iso`…), magnet, ed2k, FTP :
tout ce que Download Station sait télécharger.

![DSLoad sur Mac](docs/mac-clair.png)

<p align="center">
  <img src="docs/mac-sombre.png" width="49%" alt="Mode sombre sur Mac">
  <img src="docs/mac-reglages.png" width="49%" alt="Réglages sur Mac">
</p>

<p align="center">
  <img src="docs/ios-clair.png" width="24%" alt="iPhone">
  <img src="docs/ios-sombre.png" width="24%" alt="iPhone, mode sombre">
  <img src="docs/ios-ajout.png" width="24%" alt="Ajout de liens sur iPhone">
  <img src="docs/ios-reglages.png" width="24%" alt="Réglages sur iPhone">
</p>

<sub>Captures réalisées en mode démo (NAS simulés). Ajout de liens sur Mac : [docs/mac-ajout.png](docs/mac-ajout.png).</sub>

## Ce que fait l'app

| | |
|---|---|
| **Envoi depuis Safari** | Le bouton de l'extension liste tous les liens téléchargeables de la page (1fichier en tête), cochés d'avance. Clic droit sur un lien → « Envoyer le lien vers DSLoad ». Raccourci ⌥⇧D. |
| **Envoi direct** | L'extension Safari, le menu Partager et les raccourcis envoient **directement au NAS**, sans ouvrir l'app (identifiants lus dans le Trousseau partagé). En cas d'échec, les liens attendent dans l'app. |
| **Autres entrées** | Glisser-déposer sur la fenêtre, ⇧⌘V, détection du presse-papiers, menu Partager, menu Services (macOS), Raccourcis/Siri, URL `dsload://add?url=…&nas=Bureau`. |
| **Plusieurs NAS** | Bureau, Salon, Grenier… Chacun avec une adresse locale et une adresse distante : DSLoad essaie le réseau local puis bascule tout seul sur l'accès distant. Modèle et température affichés. |
| **Double authentification** | Le code OTP n'est demandé **qu'une fois par NAS et par appareil** : DSLoad enregistre l'appareil auprès de DSM (jeton conservé dans le Trousseau). En option, DSLoad peut générer les codes lui-même à partir de la clé secrète. |
| **Rangement automatique** | Règles : « épisodes de série → video/Séries », « .mkv → video/Films », « .iso → Salon/iso »… Pour 1fichier (nom inconnu à l'envoi), le fichier est **déplacé sur le NAS une fois téléchargé**. |
| **Extraction des archives** | ZIP, RAR (multi-parties), 7z, tar… **extraits par le NAS lui-même**, automatiquement ou d'un clic (aussi depuis la notification), avec une liste de mots de passe à essayer. |
| **Suivi** | Progression, débit, temps restant, pause/reprise/suppression, recherche, filtres, notifications de fin et d'échec (avec explication), pastille sur l'icône. |
| **Widgets en temps réel** | Petit / moyen / grand (+ écran verrouillé sur iPhone). Le widget interroge lui-même les NAS, projette la progression minute par minute, décompte le temps restant à la seconde, et propose pause / reprise / actualisation. |
| **Live Activity** (iPhone) | Téléchargement en cours sur l'écran verrouillé et dans la Dynamic Island, animé par le système même app fermée. |
| **Barre des menus** (Mac) | Coup d'œil sur les téléchargements, envoi du presse-papiers ; DSLoad reste actif fenêtre fermée. |
| **1fichier premium** (facultatif) | Avec votre clé API : nom et taille des fichiers avant l'envoi, liens morts repérés. |

## Synchronisation iCloud

Activée par défaut (Réglages → Général → iCloud) : configurez vos NAS **une seule fois**, sur le
Mac par exemple, et l'iPhone et l'iPad les reçoivent automatiquement.

- Réglages (NAS, adresses, règles, options) : stockage clé-valeur iCloud.
- Mots de passe, clé OTP, clé API 1fichier, mots de passe d'archives : **Trousseau iCloud**
  (chiffré de bout en bout par Apple ; visibles dans l'app Mots de passe sous « DSLoad »).
- Le **jeton d'appareil DSM** reste propre à chaque appareil : DSM le délivre à un appareil précis.
  Sur un nouvel appareil, le code OTP est donc demandé **une seule fois**.

Prérequis : Trousseau iCloud activé sur chaque appareil, même identifiant Apple.

## Sécurité

- Mots de passe, jetons d'appareil DSM, clé TOTP, clé API 1fichier, mots de passe d'archives :
  **uniquement dans le Trousseau** (Trousseau iCloud si la synchronisation est active, sauf le
  jeton d'appareil, toujours local), jamais dans les réglages ni dans ce dépôt.
- Connexion en HTTPS. Un certificat auto-signé (DSM en local) n'est accepté que si vous
  approuvez **son empreinte SHA-256 précise** ; aucune désactivation globale de TLS.
- Le mot de passe est envoyé en POST (jamais dans une URL).

## Compiler et installer sur le Mac

Prérequis : Xcode 26 ou plus récent, et Homebrew.

**Sur Mac, le plus simple :** `./Scripts/run-signed.sh` demande une fois le Team ID et l'identifiant de l'app (ex. `fr.monnom.DSLoad`), compile la
version signée, l'installe dans `~/Applications` et reprend les réglages et identifiants de la
version non signée (`run-local.sh`). **iPhone et iPad :** `./Scripts/install-devices.sh` installe la
dernière version sur tous les appareils appairés à ce Mac, par câble ou en Wi-Fi (premier appairage
par câble, puis Mode développeur activé sur l'appareil).

**TestFlight :** `./Scripts/testflight.sh` envoie la version iPhone/iPad à TestFlight ; vos appareils
la reçoivent ensuite où qu'ils soient. Une seule fois avant : dans App Store Connect › Apps › « + »
› Nouvelle app, plateforme iOS, identifiant de lot = votre `DSLOAD_BUNDLE_ID`, nom au choix (unique sur
l'App Store, ex. « DSLoad Martin »), puis TestFlight › Tests internes › ajouter votre compte.

```bash
# 1. Récupérer le code (dans le dossier de votre choix)
git clone https://github.com/ledzepp59/DSLoad.Public.git
cd DSLoad.Public

# 2. Outil de génération du projet Xcode
brew install xcodegen

# 3. Votre identifiant d'équipe Apple (developer.apple.com → Membership → Team ID)
cp Config/Local.xcconfig.example Config/Local.xcconfig
open -e Config/Local.xcconfig          # votre Team ID et votre identifiant d'app (DSLOAD_BUNDLE_ID)

# 4. Générer et ouvrir le projet
xcodegen generate
open DSLoad.xcodeproj
```

Dans Xcode :

1. **Xcode → Réglages → Comptes** : vérifiez que votre compte développeur est connecté.
2. Choisissez le schéma **DSLoad-macOS** et la destination **Mon Mac**, puis **⌘R**.
   La signature est automatique : Xcode crée tout seul les identifiants d'app, l'App Group
   `group.<DSLOAD_BUNDLE_ID>`, le groupe de Trousseau partagé et le stockage iCloud.
   (Si Xcode signale une capacité manquante, cliquez sur « Try Again » ou ajoutez votre compte
   dans Signing & Capabilities.)
3. Safari → **Réglages → Extensions** → cochez **DSLoad**, puis « Toujours autoriser sur tous les sites »
   (nécessaire pour lister les liens de la page).
4. Pour l'iPhone : schéma **DSLoad-iOS**, branchez l'iPhone (ou même réseau Wi-Fi), **⌘R**.
   Sur l'iPhone : Réglages → Safari → Extensions → DSLoad.

Pour une app « installée » durablement sur le Mac : **Product → Archive**, puis
**Distribute App → Custom → Direct Distribution / Copy App**, et placez DSLoad.app dans Applications.

> Après chaque `git pull`, relancez `xcodegen generate` (le projet Xcode n'est pas versionné).

### Sans compte développeur (en attendant son activation)

```bash
cd ~/Developer/DSLoad
./Scripts/run-local.sh
```

Le script compile une version **non signée** et l'installe dans `~/Applications`. L'app
principale fonctionne entièrement (NAS, OTP, téléchargements, extraction, rangement, barre des
menus) ; les mots de passe vont dans le Trousseau classique du Mac. Les extensions Safari et
Partager, les widgets et la synchronisation iCloud demandent la version signée (Team ID).

### Mode démo

Pour découvrir l'app sans NAS (trois NAS simulés, téléchargements qui progressent, rien n'est
enregistré) : dans Xcode, **Product → Scheme → Edit Scheme… → Run → Arguments**, ajoutez
`-DSLoadDemo YES`. Ou, une fois l'app compilée : `open DSLoad.app --args -DSLoadDemo YES`.

## Configurer les NAS

Réglages → NAS → « Ajouter un NAS » :

| Champ | Exemple |
|---|---|
| Nom | Bureau |
| Compte | admin |
| Réseau local | `192.168.1.10` (HTTPS 5001 par défaut ; `192.168.1.10:5000` pour HTTP) |
| Accès distant | `monnas.synology.me:5001` (ou le port redirigé vers ce NAS sur la box) |
| Dossier par défaut | `video` ou vide (dossier par défaut de Download Station) |

À la première connexion, DSLoad demande le code de vérification à 6 chiffres, puis ne le redemande plus.
Si le certificat local est auto-signé, DSLoad affiche son empreinte et vous demande de l'approuver.

À faire une fois dans DSM (sur chaque NAS) :

- **Download Station → Paramètres → Hébergement de fichiers → 1fichier** : renseigner le compte
  premium, pour que le NAS télécharge en premium.
- **Download Station → Paramètres → Extraction automatique** (facultatif) : extraction même quand DSLoad est fermé.
- Le compte doit avoir accès à **Download Station** et, pour parcourir les dossiers, extraire et ranger, à **File Station**.

**QuickConnect** : renseignez l'identifiant QuickConnect du NAS (champ « QuickConnect »,
ex. `monnas`). DSLoad demande alors à Synology toutes les routes possibles et les essaie dans
l'ordre : réseau local (alias `*.direct.quickconnect.to`, au certificat valide), accès direct par
Internet (si un port est redirigé), puis le relais QuickConnect, qui fonctionne sans aucune
configuration de la box (débit plus limité). Chaque NAS a son propre identifiant QuickConnect.
Alternative : l'adresse DDNS (`monnas.synology.me`) avec un port redirigé vers chaque NAS, ou un VPN.

Le bouton **Tester la connexion** (fiche du NAS) vérifie chaque adresse, le certificat,
Download Station, File Station et le compte, et indique précisément ce qui coince.

## Architecture

```
Sources/DSLoadKit/        Logique pure Swift, testée (swift test, y compris sous Linux)
  Synology/               Client Web API DSM : Auth (OTP + jeton d'appareil), DownloadStation2/1,
                          FileStation (dossiers, extraction, déplacement), DSM.Info
  Networking/             Transport HTTP, épinglage de certificat
  Security/               Trousseau, TOTP (RFC 6238), empreintes
  Routing/                Règles de rangement, répartition des liens par NAS/dossier
  Links/                  Extraction des liens, 1fichier, schéma dsload://, boîte partagée
  Models/                 Tâches, réglages, instantané pour les widgets, mise en forme
App/Shared/               App SwiftUI commune macOS / iOS (modèle, vues, notifications, intents)
App/macOS, App/iOS        Spécificités (barre des menus, Dock, arrière-plan, Live Activity)
Extensions/Safari/        Extension Safari (JS : popup, menu contextuel) + pont natif
Extensions/Share/         Extension « Partager »
Extensions/Widgets/       Widgets WidgetKit + Live Activity
Extensions/Shared/        Code commun app + extensions (environnement partagé, envoi rapide)
project.yml               Description du projet Xcode (XcodeGen)
```

API Synology utilisées : `SYNO.API.Info`, `SYNO.API.Auth` (v6+ avec `enable_device_token`),
`SYNO.DownloadStation2.Task` (DSM 7) avec repli sur `SYNO.DownloadStation.Task`,
`SYNO.FileStation.List`, `SYNO.FileStation.Extract`, `SYNO.FileStation.CopyMove`, `SYNO.DSM.Info`.
Testé en simulation ; modèles visés : DS418play, DS418, DS1621+ sous DSM 7.

## Tests

```bash
swift test        # ~60 tests : TOTP (RFC 6238), faux DSM (OTP, jeton d'appareil, session expirée,
                  # bascule d'adresse, connexions simultanées, pas de doublon), Download Station
                  # v1/v2, extraction et archives en plusieurs parties, QuickConnect, diagnostic,
                  # règles de rangement, liens, widgets, mode démo…
```

La CI GitHub lance ces tests à chaque envoi. La compilation macOS/iOS (« Apple ») et les captures
d'écran en mode démo (« Captures ») se lancent à la demande (onglet Actions → Run workflow, ou
`[ci mac]` / `[shots]` dans le message de commit), les minutes macOS étant comptées ×10.

## Licence

MIT — voir [LICENSE](LICENSE).
