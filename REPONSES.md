# Partie B — Sous le capot

## 1. Couches et cache
* **Instructions qui changent rarement (en cache) :** `FROM node:24-alpine`, `WORKDIR /app`, `COPY package*.json ./` et `RUN npm ci` (tant que les dépendances ne sont pas modifiées).
* **Instructions qui changent à chaque commit :** `COPY . .`, `RUN npm run build`, ainsi que les métadonnées de build (`ARG`/`ENV GIT_SHA`, `BUILD_DATE`).
* **Pourquoi `COPY package*.json` avant `COPY . .` ?** Docker/Podman invalide le cache d'une couche dès qu'un fichier copié change, ainsi que toutes les couches suivantes. En copiant d'abord uniquement `package*.json` et en lançant `npm ci`, la réinstallation des dépendances reste en cache tant que les paquets ne changent pas, même si on modifie le code source (`src/`, `README.md`, etc.).

## 2. `.dockerignore`
Si on supprime `.dockerignore`, tout le contenu du dossier local est envoyé dans le contexte de build puis copié par `COPY . .` :
* **`.env` :** risque critique de sécurité (les mots de passe, tokens ou `DATABASE_URL` locaux seraient embarqués dans l'image et exposés si elle est publique).
* **`node_modules` :** dossier très lourd qui ralentit fortement le build et peut écraser les dépendances compilées pour Linux/Alpine par celles de la machine hôte.
* **`dist` et `.git` :** fichiers inutiles ou régénérés pendant le build qui alourdissent l'image (et `.git` expose l'historique complet du dépôt).

## 3. Image vs conteneur
* **Différence :** Une **image** est un modèle figé, en lecture seule (le « plan » contenant l'OS minimal, Node, les dépendances et le code compilé). Un **conteneur** est une instance en cours d'exécution créée à partir de cette image, avec sa propre couche d'écriture, son réseau et ses variables d'environnement.
* **Que devient un conteneur arrêté ?** Il conserve son état et son système de fichiers sur le disque (visible avec `podman ps -a` / `docker ps -a`) jusqu'à ce qu'on le supprime manuellement, **sauf** s'il a été lancé avec `--rm`, auquel cas il est supprimé automatiquement dès qu'il s'arrête.

## 4. `npm ci` vs `npm install`
* **Pourquoi `npm ci` dans le Dockerfile ?** `npm ci` (Clean Install) est conçu pour l'automatisation : il supprime `node_modules` s'il existe, installe strictement les versions du lockfile sans jamais le modifier, et échoue immédiatement si `package.json` et `package-lock.json` ne sont pas synchronisés.
* **Ce que `package-lock.json` garantit :** `package.json` utilise des plages de versions (ex. `^1.1.3`), ce qui peut installer des versions différentes d'un jour à l'autre. `package-lock.json` fige la **version exacte** de chaque dépendance et de toutes ses sous-dépendances, garantissant un build 100 % reproductible.

## 5. La taille
Une image de 400 Mo pose plusieurs problèmes en production :
* **Déploiements lents :** `docker push` vers GHCR et surtout le téléchargement (`pull`) par Render à chaque mise à jour ou redémarrage prennent beaucoup plus de temps (démarrage à froid ralenti).
* **Coûts et ressources :** plus d'espace disque consommé sur le registre et les serveurs, et plus de bande passante.
* **Sécurité :** une image lourde embarque des outils de build et des `devDependencies` inutiles en production, ce qui augmente la surface d'attaque.

## 6. `localhost`
* **Pourquoi ça échoue dans le conteneur ?** Dans un conteneur, `localhost` (ou `127.0.0.1`) désigne toujours **le conteneur lui-même**, et non la machine hôte ni les autres conteneurs. Comme Postgres ne tourne pas dans le conteneur `excuses`, la connexion est refusée. En local (hors conteneur), l'application et la base partagent la même interface réseau hôte, donc `localhost` fonctionne.
* **Que faut-il à la place ?** En local avec des conteneurs sur le même réseau (`excuses-net`), il faut utiliser le **nom du conteneur** (`db`, résolu par le DNS interne du réseau). En production (Render + Neon), il faut utiliser le **nom de domaine public** du serveur de base de données fourni dans la `DATABASE_URL`.

---

# TP3 — Inspection continue & Sabotage

## Étape A2.1 — Constats des patchs 1 à 3
* **Patch 1 (`01-...`) :** bloqué par le job `security` (`gitleaks`) — détection d'un secret en clair dans `<fichier:ligne>`.
* **Patch 2 (`02-...`) :** bloqué par le job `test` (`npm run lint` / `npm test`) — régression détectée dans `<fichier:ligne>`.
* **Patch 3 (`03-...`) :** bloqué par le job `image` (`Trivy`) — dépendance vulnérable (`HIGH`/`CRITICAL`) ajoutée dans `package.json` / `package-lock.json`.

## Étape A2.4 — Fiche d'incident (Patch 4 : `04-piege-qui-passe.patch`)
* **Date / Commit :** `<sha du merge sabotage-04>`
* **Symptôme en production :** la route `GET /excuses/random` répond en **HTTP 500** (`Internal Server Error`), tandis que `/health` et `/excuses` continuent de répondre en `200 OK`.
* **Cause racine :** `<fichier et ligne exacte affichés par grep/diff sur patches/04-piege-qui-passe.patch>` (erreur déclenchée uniquement à l'exécution de `/excuses/random`, non couverte par les tests unitaires/e2e).
* **Résolution immédiate :** rollback via le Deploy Hook Render vers le tag `sha-<ancien_sha>` précédent.
* **Action préventive :** ajout d'un **smoke test** conteneurisé (`docker run` + Postgres + `curl -f http://localhost:3000/excuses/random`) avant le `docker push` vers GHCR.

## Partie B — Sous le capot

### 1. Épinglage par SHA vs tag mutable (`@v4`)
Un tag Git (`@v4`) est **mutable** : si le compte du mainteneur ou le dépôt de l'action est compromis, l'attaquant peut déplacer le tag `@v4` vers un commit malveillant, qui sera exécuté automatiquement par tous les pipelines utilisant `@v4` (avec accès aux secrets du job). Un **SHA de commit complet** pointe vers un arbre Git immuable vérifié cryptographiquement : le code exécuté ne peut pas changer silencieusement.

### 2. Faux positif vs faux négatif (`Trivy` / `gitleaks`)
* **Faux positif :** `gitleaks` bloque un exemple de fausse clé API dans un fichier de test ou de documentation (`EXAMPLE_KEY=abc123...`), ou `Trivy` signale une CVE sur une fonction d'une bibliothèque jamais appelée par l'application.
* **Faux négatif :** un vrai secret (token actif) n'est pas détecté par les règles regex de `gitleaks`, ou une vulnérabilité critique récente n'est pas encore dans la base `Trivy`.
* **Le plus dangereux ici :** le **faux négatif**, car il laisse passer une faille critique ou un secret compromis jusqu'en production sans alerte, alors qu'un faux positif bloque temporairement le pipeline et se corrige après vérification.

### 3. Tester l'image (`Trivy`) vs seulement le code source (`npm audit`)
`npm audit` n'analyse que les dépendances déclarées dans `package-lock.json`. Or l'image finale embarque aussi un **système d'exploitation de base** (paquets Debian/Alpine, OpenSSL, libc, Node.js lui-même) qui peut contenir des failles critiques. Scanner l'image finale (`excuses:ci`) vérifie exactement l'artefact tel qu'il sera exécuté en production.

### 4. Placement des garde-fous pour `/excuses/random`
* **Avant build (`PR` & `push`) :** `gitleaks` (secrets), `lint` (syntaxe/style), `test` unitaire (logique isolée), `test:e2e` (contrat API).
* **Après build, avant publication (`push` sur `main`) :** `Trivy` (CVE OS + dépendances prod dans l'image) et **Smoke test** (démarrage réel du conteneur avec PostgreSQL et appel HTTP `curl -f` sur `/health` et `/excuses/random` pour bloquer toute erreur 500 avant le `push` et le déploiement).

### 5. Pourquoi chaque garde-fou des patchs 1 à 3 est irremplaçable
* **Le secret (Patch 1)** compile et passe tous les tests fonctionnels : seul un scanner de motifs/entropie comme `gitleaks` peut l'intercepter.
* **Le bug applicatif/lint (Patch 2)** n'est ni un secret ni une CVE connue : seuls l'analyse statique (`lint`) et les tests (`test`/`test:e2e`) détectent un comportement cassé.
* **La dépendance vulnérable (Patch 3)** ne casse pas le code ni les tests et n'expose pas de secret : seule une base de vulnérabilités (`Trivy`) sait qu'une version précise d'un paquet contient une CVE `HIGH` ou `CRITICAL`.
# TP2 — Partie B : Sous le capot

## 1. `actions/checkout` et `actions/setup-node`
* **Sous le capot :** `actions/checkout` clone le dépôt GitHub sur le runner à la révision exacte du commit/PR. `actions/setup-node` télécharge, installe et ajoute au `PATH` la version demandée de Node.js (v24).
* **Pourquoi `checkout` avant `npm ci` ?** Sans `checkout`, le dossier de travail du runner est vide : `npm ci` ne trouverait ni `package.json` ni `package-lock.json`.
* **Si on retire `setup-node` :** le runner utilise la version de Node préinstallée par défaut sur l'image Ubuntu (qui peut être plus ancienne ou incompatible avec le projet) au lieu de la version 24 imposée.

## 2. `sha-...` vs `latest`
* **Pourquoi `sha-...` est préférable :** `latest` est un tag mutable qui est écrasé à chaque build (on ne sait pas quelle version exacte tourne en production et le cache peut servir une ancienne image). `sha-...` est immuable et lie directement l'image au commit exact.
* **Retour arrière (rollback) :** comme chaque version reste conservée avec son propre tag `sha-...` dans GHCR, il suffit de redéployer l'ancien tag `sha-...` via le Deploy Hook pour revenir immédiatement à l'état précédent.

## 3. `GITHUB_TOKEN` vs PAT
* **Pourquoi `GITHUB_TOKEN` est plus sûr :** il est généré automatiquement par GitHub Actions pour chaque run, sans avoir à stocker un secret personnel dans les paramètres du dépôt.
* **Limites :** sa durée de vie est limitée à la seule exécution du job (il expire dès la fin du run) et ses permissions (`scope`) sont restreintes au strict nécessaire déclaré dans `permissions:` (ici `packages: write` sur le dépôt courant uniquement).

## 4. Secrets et variables
* **`RENDER_DEPLOY_HOOK` (Secret) vs `APP_URL` (Variable) :** `APP_URL` est l'adresse publique de l'application, sans danger si elle est affichée dans les logs. `RENDER_DEPLOY_HOOK` est une URL authentifiée qui permet à n'importe qui la possédant de déclencher des déploiements sur le service : il doit donc être masqué dans les logs (`***`).
* **En cas de fuite du Deploy Hook :** il faut immédiatement cliquer sur **Regenerate** dans Render (Settings → Deploy Hook) pour invalider l'ancienne URL, puis mettre à jour le secret `RENDER_DEPLOY_HOOK` sur GitHub.

## 5. CI vs CD, livraison vs déploiement
* **Job `test` (CI) vs job `deploy` (CD) :** la CI (Intégration Continue) vérifie automatiquement la qualité et le bon fonctionnement du code à chaque modification (`lint`, `build`, `test`, `test:e2e`). La CD automatise la mise à disposition en production.
* **Livraison continue vs Déploiement continu :** en *livraison continue*, l'artefact est prêt et validé mais la mise en production attend une validation humaine. En *déploiement continu*, tout changement validé sur `main` part automatiquement en production sans action manuelle — c'est exactement où se situe notre pipeline.

## 6. `if: failure()` au niveau du job
* **Pourquoi au niveau du job `notify-ko` :** comme `notify-ko` déclare `needs: [test, image, deploy]`, GitHub saute par défaut un job dès qu'un de ses parents échoue. Ajouter `if: failure()` au niveau du job force son exécution uniquement lorsqu'un des jobs requis a échoué.
* **Si on le mettait dans un step :** le job `notify-ko` entier serait ignoré (`skipped`) dès l'échec de `test`, `image` ou `deploy`, donc le step ne serait jamais atteint.
