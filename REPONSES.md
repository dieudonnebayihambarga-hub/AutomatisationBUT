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
