# --- Étape 1 : Build ---
FROM docker.io/library/node:24-alpine AS build
WORKDIR /app

COPY package*.json ./
RUN npm ci

COPY . .
RUN npm run build

# --- Étape 2 : Runtime ---
FROM docker.io/library/node:24-alpine
WORKDIR /app

COPY package*.json ./
RUN npm ci --omit=dev

COPY --from=build /app/dist ./dist

ARG GIT_SHA
ARG BUILD_DATE
ENV GIT_SHA=${GIT_SHA}
ENV BUILD_DATE=${BUILD_DATE}
LABEL org.opencontainers.image.source="https://github.com/dieudonnebayihambarga-hub/AutomatisationBUT"

USER node
EXPOSE 3000
CMD ["node", "dist/main.js"]
