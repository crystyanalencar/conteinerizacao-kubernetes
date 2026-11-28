# syntax=docker/dockerfile:1

# Imagem do frontend: build do React (estágio 1) servido pelo NGINX (estágio 2).
# Contexto do build: a raiz de trabalho-pratico-u1/ (ver nginx/Dockerfile.dockerignore).
#   docker build -f nginx/Dockerfile -t guess-frontend:1.0 .

ARG NODE_VERSION=18.17.0
ARG NGINX_VERSION=1.28-alpine

# ---- Estágio 1: build do React ----
FROM node:${NODE_VERSION}-alpine AS build
WORKDIR /app

# O Cypress (devDependency) baixa um binário de centenas de MB no install; o build não usa.
ENV CYPRESS_INSTALL_BINARY=0

# Dependências primeiro: só refaz o npm ci quando package*.json mudar.
COPY frontend/package.json frontend/package-lock.json ./
RUN npm ci

COPY frontend/ ./

# O Create React App grava REACT_APP_* no JavaScript durante o build.
# /api = mesma origem do NGINX, que repassa para o backend.
ARG REACT_APP_BACKEND_URL=/api
RUN npm run build

# ---- Estágio 2: NGINX servindo o build ----
FROM nginx:${NGINX_VERSION}
COPY --from=build /app/build /usr/share/nginx/html
COPY nginx/default.conf /etc/nginx/conf.d/default.conf
EXPOSE 80
