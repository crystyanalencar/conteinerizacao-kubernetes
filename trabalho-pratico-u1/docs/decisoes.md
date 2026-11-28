# Decisões de projeto

Como a estrutura em contêineres do `guess_game` foi montada e por quê. Foi feita em camadas: cada
peça entra, é testada sozinha e só então a próxima começa. Para cada camada: o que entrou, por quê,
como foi provado e o que se observou.

## Objetivo

Empacotar o jogo de adivinhação ([fams/guess_game](https://github.com/fams/guess_game)) com Docker
Compose em três papéis:

- **backend** Flask (Python 3.12), em mais de uma instância;
- **Postgres**, com os dados num volume persistente;
- **NGINX**, servindo o frontend React (node 18) e fazendo proxy reverso com balanceamento de carga
  entre as instâncias do backend.

Requisitos transversais: reinício automático de contêiner que falhar, e atualização de qualquer
componente apenas trocando a versão (tag) da imagem.

**Restrição que guia todas as decisões:** o código do jogo não é alterado. Tudo o que precisar de
ajuste se resolve na infraestrutura (Dockerfile, variáveis de ambiente, compose, NGINX).

## Linha de base: código original intacto

O primeiro commit desta pasta é o código de `fams/guess_game` no commit `2c15943` (02/07/2026),
exportado com `git archive` (só os arquivos versionados, sem o histórico nem a pasta `.git` do
original). Todos os commits seguintes são de infraestrutura e documentação.

Para conferir que o fonte não mudou:

```bash
git diff 83decb6 HEAD --stat -- .     # 83decb6 = commit de base; só devem aparecer infraestrutura e docs
```

ou, comparando com o original:

```bash
git clone https://github.com/fams/guess_game.git /tmp/original
diff -rq /tmp/original . -x .git
```

**Por que repositório próprio e não fork:** o repositório reúne os trabalhos da disciplina (a
Unidade 2, de Kubernetes, deve reaproveitar as imagens daqui). O fork daria a comparação com o
original "de graça" no GitHub; o commit de base e o `diff` acima cumprem o mesmo papel.

## Reconhecimento: o que os arquivos do projeto dizem

Antes de escrever qualquer Dockerfile, a leitura dos arquivos do original respondeu o que o backend
precisa para rodar.

| Arquivo | Achado | Consequência |
|---|---|---|
| `start-backend.sh` | Define `FLASK_APP=run.py`, seis variáveis `FLASK_DB_*` e sobe com `flask run --host=0.0.0.0 --port=5000`. | É a receita do contêiner: comando, porta e variáveis. |
| `start-backend.sh` | Fixa `FLASK_DB_HOST="localhost"`. | O script não é usado na imagem: dentro do contêiner, `localhost` é o próprio backend, não o Postgres. Comando vai no `CMD`; variáveis de banco vão para o compose, com o host igual ao nome do serviço do Postgres. Evita também o problema de fim de linha CRLF que o README do original menciona. |
| `run.py` | `from guess import create_app`; `app = create_app()`. | `FLASK_APP=run.py` basta para o `flask run` achar a aplicação. |
| `requirements.txt` | Flask 3.0.3, Flask-Cors, boto3, `psycopg2-binary`, OpenTelemetry (sem versão fixa). | `psycopg2-binary` já vem compilado: `python:3.12-slim` basta, sem compilador. As versões não são alteradas (seria mexer no projeto). |
| `requirements-freeze.txt` | Vazio (0 bytes). | O arquivo que vale é o `requirements.txt`. |
| `guess/__init__.py` | O tipo de banco vem de `FLASK_DB_TYPE`; **sem ela, o padrão é DynamoDB** (AWS). | A variável é obrigatória em todo lugar onde o backend rodar. |
| `guess/__init__.py` | A conexão com o Postgres é aberta na criação da aplicação; se falhar, a aplicação não sobe. | No compose, o backend precisa esperar o banco ficar pronto (`depends_on` com `condition: service_healthy`), e o `restart:` cobre o resto. |
| `guess/__init__.py` | Rota `GET /health` responde `{"status": "ok"}`. | Usada para testar a imagem sozinha e como `healthcheck` do backend. |
| `guess/__init__.py` | A string de conexão do Postgres usa `DB_NAME`, `DB_USER`, `DB_PASSWORD` e `DB_HOST`; `FLASK_DB_PORT` não é lida. | O Postgres fica na porta padrão 5432. |
| `guess/__init__.py` | `print(app.config)` na inicialização. | A configuração inteira, inclusive a senha do banco, aparece no log do backend. Não é corrigido (é código do jogo); fica registrado como limitação. |
| `guess/game_routes.py` | Rotas `POST /create` e `POST /guess/<game_id>`, sem prefixo `/api`. | O NGINX precisa encaminhar essas rotas ao backend; o caminho exato depende de como o frontend chama a API. |
| `.gitignore` | Ignora `Dockerfile-front-local`, `Dockerfile-otel`, `Dockerfile-no-otel` e `docker-compose-local.yaml` (os nomes usados pelo autor), além de `db/*`. | Os arquivos deste trabalho usam os nomes padrão (`Dockerfile`, `docker-compose.yml`), que não estão na lista. Nada de dados em `./db`: o banco usa volume nomeado. |

## Camada 1: imagem do backend

```dockerfile
FROM python:3.12-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY . .
ENV FLASK_APP=run.py
EXPOSE 5000
CMD ["flask", "run", "--host=0.0.0.0", "--port=5000"]
```

| Decisão | Por quê |
|---|---|
| `python:3.12-slim` | Versão pedida no enunciado; `slim` é menor e suficiente. |
| `requirements.txt` copiado e instalado **antes** do código | O código muda com frequência e as dependências, raramente. Nessa ordem, mudar o código reaproveita do cache a camada do `pip install`. |
| `--no-cache-dir` | Não guarda o cache do pip dentro da imagem. |
| Só `FLASK_APP` no `ENV` | É fixo da aplicação. As variáveis de banco mudam por ambiente e ficam no compose; senha não fica gravada na imagem. |
| `--host=0.0.0.0` | Com `127.0.0.1`, o Flask só aceitaria conexões de dentro do próprio contêiner, e o NGINX não chegaria nele. |
| `CMD` na forma exec | O Flask vira o PID 1 e recebe o SIGTERM do `docker stop`. Na forma shell, o PID 1 seria o `sh`, que não repassa o sinal, e o contêiner só pararia no SIGKILL após 10 s. |
| `pip` e não `uv` | O `uv pip install --system` lê o mesmo `requirements.txt` e seria mais rápido, mas com poucas dependências o ganho é pequeno e o `pip` é o padrão das aulas. `uv sync` foi descartado porque exigiria `pyproject.toml` e `uv.lock`, mudando a estrutura do projeto. |

**Avisos do build, aceitos:** o pip avisa que roda como root e que há versão nova. O primeiro não se
aplica a contêiner (a imagem só tem esta aplicação, não há Python do sistema a proteger); o segundo
não é seguido para o build não depender da data em que roda. O contêiner também **executa** como
root; rodar com usuário próprio (`USER`) é a melhoria natural de segurança.

**Ambiente:** o pacote `docker.io` do Ubuntu não traz o BuildKit; o `docker build` caía no builder
legado (aviso `DEPRECATED`). Resolvido instalando o pacote `docker-buildx`. As versões recentes do
`docker compose build` também dependem dele.

**Como testar a imagem sozinha:** `guess-backend:1.0` com SQLite, sem Postgres:

```bash
docker run --rm -p 5000:5000 -e FLASK_DB_TYPE=sqlite -e FLASK_DB_PATH=/tmp/game.sqlite guess-backend:1.0
curl -i http://localhost:5000/health
```

Resultado observado (28/11, com `-d --name teste-backend` para liberar o terminal):

- `docker logs`: a configuração impressa traz `'DB_TYPE': 'sqlite'` e `'DB_PATH': '/tmp/game.sqlite'`
  (o Flask lê as variáveis `FLASK_*` e tira o prefixo) e `Running on all addresses (0.0.0.0)`,
  que é o que permite o `-p 5000:5000` alcançar o servidor de fora do container.
- `curl -i localhost:5000/health`: `HTTP/1.1 200 OK`, `Content-Type: application/json`,
  corpo `{"status":"ok"}`. Também veio `Access-Control-Allow-Origin: *` (CORS aberto no backend),
  o que importa se o frontend chamar a API em outra origem.
- O aviso `This is a development server` é esperado: o `CMD` usa `flask run`. Fica como limitação
  conhecida; não impede o trabalho.

### `.dockerignore` do backend

O `COPY . .` copia o contexto inteiro do build, e o Docker não lê o `.gitignore`. Sem
`.dockerignore`, entravam na imagem o frontend, os testes, a pasta `.idea`, o `.git` e o
`start-backend.sh`, que traz uma senha fixa (`FLASK_DB_PASSWORD="secretpass"`).

O arquivo `trabalho-pratico-u1/.dockerignore` deixa de fora:

| Item | Por quê |
|---|---|
| `frontend`, `docs`, `README.md` | Não são o backend; o frontend ganha imagem própria. |
| `.git`, `.gitignore`, `.gitattributes`, `.idea` | Controle de versão e configuração do editor. |
| `tests`, `requirements-dev.txt` | Testes e dependências de desenvolvimento não vão para a imagem que roda. |
| `Dockerfile`, `.dockerignore` | Instruções do build, não arquivos da aplicação. |
| `requirements-freeze.txt` | Vazio; o build usa o `requirements.txt`. |
| `start-backend.sh` | Script local do autor, não usado pelo `CMD`, e com senha fixa. |

Conferência: `docker run --rm guess-backend:1.0 ls /app` passou a listar só `guess`,
`repository`, `requirements.txt` e `run.py`.

## Camada 2: imagem do frontend (React + NGINX)

Arquivos novos, todos em `nginx/`; nada dentro de `frontend/` foi alterado (inclusive o
`frontend/default.conf` original, que continua lá e não é usado).

| Arquivo | Papel |
|---|---|
| `nginx/Dockerfile` | Build em dois estágios: Node compila o React, NGINX serve o resultado. |
| `nginx/Dockerfile.dockerignore` | O que entra no contexto deste build (só o fonte do frontend e a configuração do NGINX). |
| `nginx/default.conf` | Serve o React e faz proxy reverso de `/api/` para as réplicas do backend. |

```bash
docker build -f nginx/Dockerfile -t guess-frontend:1.0 .
```

### Como o React encontra o backend

`Maker.tsx` e `Breaker.tsx` chamam `fetch(\`${process.env.REACT_APP_BACKEND_URL}/create\`)` e
`.../guess/<id>`. O projeto é Create React App (`react-scripts`): variáveis `REACT_APP_*` são lidas
**no `npm run build`** e gravadas como texto no JavaScript gerado. Depois do build não há como mudá-las
com `-e` no container. Por isso ela é um `ARG` do Dockerfile, e não um `ENV` de execução.

**Valor escolhido: `/api`.** O navegador chama `/api/create` na mesma origem que serviu a página (o
NGINX), e o NGINX repassa ao backend. Alternativa descartada: `http://localhost:5000`, que faria o
navegador falar direto com uma instância do backend. Não haveria balanceamento nem proxy reverso, que
são requisitos, e seria preciso publicar a porta do backend.

### Decisões do Dockerfile

- **Dois estágios (`AS build` + `nginx`).** Node, `node_modules` e o fonte ficam só no primeiro
  estágio; a imagem final leva apenas a pasta `build/` (HTML, JS e CSS estáticos). Resultado:
  `guess-frontend:1.0` com 93,8 MB.
- **`node:18.17.0-alpine`**: a versão que o README original pede (`nvm install 18.17.0`).
- **Versões em `ARG` (`NODE_VERSION`, `NGINX_VERSION`)**: trocar a versão de um componente é mudar um
  argumento, sem editar o Dockerfile. O compose vai passar esses valores.
- **`COPY package*.json` antes do resto + `npm ci`**: mesma lógica de cache do backend. `npm ci`
  instala exatamente o `package-lock.json`, que existe no projeto.
- **`CYPRESS_INSTALL_BINARY=0`**: o Cypress é devDependency (testes de navegador) e, sem isso, o
  `npm ci` baixa um binário de centenas de MB que o build não usa. As outras devDependencies ficam,
  porque o build precisa delas (o TypeScript, por exemplo).

### Por que contexto na raiz e um `.dockerignore` por Dockerfile

O NGINX precisa de dois lugares: `frontend/` (o fonte) e `nginx/default.conf` (a configuração). O
contexto do build é a pasta que contém os dois, a raiz de `trabalho-pratico-u1/`. Mas o
`.dockerignore` da raiz é o do backend e exclui `frontend`.

O BuildKit resolve isso: um arquivo `<caminho do Dockerfile>.dockerignore` (aqui,
`nginx/Dockerfile.dockerignore`) vale só para aquele Dockerfile e substitui o da raiz. Ele é uma lista
de permissão: `*` exclui tudo, e as linhas com `!` trazem de volta só `package.json`,
`package-lock.json`, `tsconfig.json`, `public/` e `src/`. Ficam de fora `node_modules`, `cypress/`,
testes e o backend inteiro.

A alternativa de pôr o Dockerfile dentro de `frontend/` foi descartada para que o diff contra o
original continue mostrando `frontend/` intocado.

### `nginx/default.conf`

- `location /` é igual ao original: serve `/usr/share/nginx/html`, e o `try_files ... /index.html`
  faz rotas do React Router (`/maker`, `/breaker`) devolverem a página em vez de 404.
- `upstream guess_backend { server backend:5000; }`: `backend` é o nome do serviço no compose. Com
  réplicas, o DNS interno do Docker devolve um IP por réplica, e o NGINX distribui as requisições
  entre eles em round-robin (o padrão).
- `location /api/` + `proxy_pass http://guess_backend/;`: a barra final no `proxy_pass` troca o prefixo
  `/api/` por `/`. O backend recebe `/create` e `/guess/<id>`, as rotas que ele tem.
- `add_header X-Upstream $upstream_addr always;`: toda resposta da API diz qual instância atendeu. É a
  evidência do balanceamento na Camada 3.

**Limitação conhecida:** o NGINX resolve `backend` uma vez, ao iniciar. Daí decorrem dois pontos para
a Camada 3:

1. O frontend não sobe sem um host `backend` resolvível (`host not found in upstream`): ele precisa
   subir depois do backend (`depends_on`).
2. Se uma réplica for recriada com IP novo, o NGINX não fica sabendo até reiniciar. Verificar no
   teste de resiliência.

### Como foi testado

Sem compose ainda: uma rede temporária, o backend com SQLite e o nome `backend` (o mesmo que o
`upstream` procura), e o frontend na mesma rede, publicado na 8080.

```bash
docker network create guess-teste
docker run -d --rm --name backend --network guess-teste \
  -e FLASK_DB_TYPE=sqlite -e FLASK_DB_PATH=/tmp/game.sqlite guess-backend:1.0
docker run -d --rm --name frontend --network guess-teste -p 8080:80 guess-frontend:1.0
```

Resultado observado (28/11):

| Requisição | Resposta |
|---|---|
| `GET /` | `200 text/html` (página do React) |
| `GET /breaker` | `200 text/html` (o `try_files` devolve o `index.html`) |
| `GET /api/health` | `200 {"status":"ok"}`, `X-Upstream: 172.18.0.2:5000` |
| `POST /api/create` `{"password":"segredo"}` | `{"game_id":"xJjhXkje"}` |
| `POST /api/guess/xJjhXkje` `{"guess":"segxxxx"}` | `Incorrect, but you gessed 3 letters in correct positions...` |
| `POST /api/guess/xJjhXkje` `{"guess":"segredo"}` | `{"result":"Correct"}` |

No JavaScript gerado aparece `const t="/api"` antes de `fetch(... "/create")`, o que confirma que o
`ARG` chegou ao build. Limpeza: `docker stop frontend backend && docker network rm guess-teste`.
