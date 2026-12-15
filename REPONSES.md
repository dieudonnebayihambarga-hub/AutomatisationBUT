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
