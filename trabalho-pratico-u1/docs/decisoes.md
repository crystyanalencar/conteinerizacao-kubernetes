# Decisões e evidências

Complementa o [README](../README.md), que explica o design. Aqui ficam o que o código do jogo impõe,
as alternativas descartadas e o resultado dos testes. Testes rodados em 28/11/2026 (Docker 29.1.3,
Compose 2.40.3, WSL Ubuntu).

## Linha de base: código original intacto

O primeiro commit do repositório (`83decb6`) é o `fams/guess_game@2c15943` sem alteração, importado
com `git archive`. Todo commit depois dele só acrescenta infraestrutura. Prova: listar todo arquivo do original que foi modificado ou apagado.

```bash
git diff --name-status --diff-filter=MD 83decb6 -- trabalho-pratico-u1
# M  trabalho-pratico-u1/README.md
```

Só o `README.md` muda, de propósito: o enunciado exige a documentação nele. A seção nova fica no
topo e o texto original segue intacto abaixo de "README original do projeto". Todo o resto do
diff são arquivos novos (`--diff-filter=A`).

## O que o código impõe à infraestrutura

| Achado no fonte | Decisão na infra |
|---|---|
| Sem `FLASK_DB_TYPE`, o backend usa DynamoDB (`guess/__init__.py`). | `FLASK_DB_TYPE=postgres` no compose. |
| Conexão via `FLASK_DB_NAME/USER/PASSWORD/HOST`; a porta não é lida. | Postgres na 5432 padrão, `FLASK_DB_HOST=db`. |
| Conecta no banco ao iniciar e encerra se falhar. | `depends_on: db: condition: service_healthy`. |
| `CREATE TABLE IF NOT EXISTS` ao iniciar (`repository/postgres.py`); concorrente, falha numa réplica. | `postgres/01-schema.sql` cria a tabela antes (T1). |
| Uma conexão única, nunca refeita. | `depends_on.restart: true`; banco caindo sozinho é limitação documentada (T7). |
| `/health` não consulta o banco. | Healthcheck do backend = processo vivo, não banco ok. |
| React lê `REACT_APP_BACKEND_URL` no build (Create React App). | `ARG` de build, valor `/api`. |
| Rotas `/create` e `/guess/<id>`, sem prefixo. | NGINX tira o `/api/` (`proxy_pass http://guess_backend/;`). |
| `.gitignore` original ignora `Dockerfile-*` e `docker-compose-local.yaml`, não os nomes usados aqui. | Conferido com `git check-ignore`; `.env` ignorado no `.gitignore` da raiz. |

## Alternativas descartadas

| Alternativa | Por que não |
|---|---|
| Dockerfile do frontend dentro de `frontend/` | Misturaria infra com o código original; o contexto na raiz + `nginx/Dockerfile.dockerignore` (BuildKit) resolve. |
| `REACT_APP_BACKEND_URL=http://localhost:5000` | Navegador falaria direto com um backend: sem balanceamento, porta do backend exposta. |
| Upstream estático (sem `resolve`) | NGINX não veria réplicas novas nem IPs novos sem reiniciar (T6). |
| Healthcheck do backend que consulta o banco | A única rota que lê o banco devolve 500 tanto para jogo inexistente quanto para conexão morta; `POST /create` gravaria lixo. |
| Contêiner "autoheal" | Dependeria do healthcheck acima, que não existe sem mudar o código. |
| `restart: always` | Religaria até o que foi parado de propósito quando o daemon reinicia. |
| `proxy_next_upstream ... non_idempotent` (repetir POST já enviado) | Um `/create` repetido criaria dois jogos; aceito o 502 raro de uma requisição em andamento no instante da queda. |
| Bind mount `./db` para o Postgres | Depende de permissão do host; `db/*` é ignorado pelo `.gitignore` original. Volume nomeado. |
| Publicar a 5432 | Só o backend precisa do banco. |

## Testes

### T1: subida do zero (`down -v` + `up -d --build`)

Primeira tentativa: `backend-3` caiu com `duplicate key value violates unique constraint
"pg_type_typname_nsp_index"`, foi religado pelo `restart` e o `up` abortou (`dependency failed to
start: container guess-game-backend-3 is unhealthy`). Com `postgres/01-schema.sql`: os 5 contêineres
`healthy` em cerca de 20 s, sem erro no log; o Postgres registra
`running /docker-entrypoint-initdb.d/01-schema.sql`.

### T2: jogo completo pelo NGINX

`GET /` 200; `POST /api/create` → `game_id`; chute errado → `Incorrect, but you gessed 4 letters in
correct positions...`; chute certo → `Correct`. A linha está na tabela `game` do Postgres.

### T3: balanceamento

Nove `GET /api/health`, cabeçalho `X-Upstream`: `.3 .2 .4 .3 .2 .4 .3 .2 .4` (rede `front`,
`172.19.0.x:5000`). Round-robin exato entre as 3 réplicas.

### T4: persistência

Jogo criado no T2; `docker compose down` (sobra só o volume `guess-game_pgdata`); `up -d`; chute no
mesmo `game_id` → `Correct`.

### T5: queda de réplica

| Como | Resultado |
|---|---|
| `kill -9` no PID do backend pelo host (falha real) | Religado sozinho (`RestartCount` 1, `healthy`). 6 de 6 requisições 200 durante a queda; numa delas o NGINX repetiu na réplica seguinte (`X-Upstream: 172.19.0.3:5000, 172.19.0.2:5000`). |
| `docker compose exec --index 2 backend sh -c 'kill -INT 1'` (sem sudo) | Mesmo resultado: 6 de 6 requisições 200, réplica de volta em ~15 s. É o método indicado no README. |
| `docker kill` | **Não religado** (`exited`, `RestartCount` 0): o Docker trata como parada manual e o `unless-stopped` respeita. Uma requisição em 6 deu 502 no instante da queda. Religado com `docker compose up -d`. |
| 12× `POST /api/guess` logo após `kill -INT 1` numa réplica (depois do code review) | 12 de 12 com 200: conexão recusada é repetida em outra réplica mesmo sendo POST, porque nada foi enviado. Só uma requisição já em processamento na réplica que morre receberia 502. |

### T6: escala sem reiniciar o NGINX

`docker compose up -d --scale backend=5 --no-recreate`; depois de 15 s, 20 requisições = 4 em cada
um dos 5 IPs. `StartedAt` do frontend inalterado. De volta a 3: só os 3 IPs restantes.

### T7: reinício do banco

- `docker compose restart db`: os 3 backends reiniciados pelo compose (`StartedAt` novo); jogo antigo
  responde 200.
- **Limitação:** `kill -INT 1` no Postgres (cai sozinho, o `restart` religa): `/api/health` 200, mas
  `POST /api/guess` → `500 500 500`. Depois de `docker compose restart backend` → `200 200 200`.

### T8: atualização trocando a tag

| Troca | Comando | Resultado |
|---|---|---|
| `BACKEND_TAG` 1.0 → 1.1 | `up -d --build` | Backends com `guess-backend:1.1`, db intacto, mas o **frontend também foi recriado** (dependência). |
| `BACKEND_TAG` 1.1 → 1.0 | `up -d --build --no-deps backend` | Só os backends recriados; frontend intacto. Mas o `--build` reconstruiu o código atual com o nome `1.0` (code review): no rollback, o README manda **não** usar `--build`. |
| `POSTGRES_TAG` `17-alpine` → `17.12-alpine` (e volta) | `up -d` | `db` recriado com a tag nova e o mesmo volume; backends reiniciados; jogo antigo 200. |

### T9: código intacto

`git diff --stat 83decb6 -- <código do jogo>` vazio (ver Linha de base).

### T10: clone limpo

Depois do commit `48c27a0`: `git clone` do GitHub numa pasta temporária, seguindo só o README
(`cp .env.example .env`, troca da senha, `docker compose up -d --build`). Os 5 contêineres `healthy` em
cerca de 25 s; `GET http://localhost` 200; jogo criado e acertado (`Correct`); 6 requisições
alternando entre as 3 réplicas; `kill -INT 1` do README derrubou e o Docker religou a réplica. Todos os
arquivos pedidos pelo enunciado estão no clone (o `.gitignore` original não os exclui).

### T10b: clone limpo, só `docker compose up`

Depois do commit `8b05fa9` (variáveis com valor padrão, NGINX na 8080), simulando a correção feita
"do jeito mais simples": clone novo, **sem `.env`**, imagens do projeto apagadas antes, e só
`docker compose up` (sem `-d`, sem `--build`). O compose construiu as duas imagens e os 5
contêineres ficaram `healthy` em cerca de 32 s; `GET http://localhost:8080` 200; jogo criado,
chute errado e certo (`Correct`); 6 requisições alternando entre as 3 réplicas; nenhum erro de
corrida no log.

Por que os padrões: o enunciado pede a URL "após o docker-compose up". Com a senha obrigatória no
`.env`, quem pulasse o `cp .env.example .env` veria o compose parar. A senha padrão só vale na rede
interna `back` (o banco não tem porta publicada) e é trocada no `.env` em uso real.

Por que a 8080: a 80 pode estar ocupada por outro servidor web, e o Docker sem root não publica
portas abaixo de 1024.

## Segundo code review (nível high)

| Achado | Correção | Evidência |
|---|---|---|
| O build do frontend dependia do BuildKit: o builder clássico ignora `nginx/Dockerfile.dockerignore` e usaria o `.dockerignore` da raiz, que excluía `frontend/` | O backend passou a copiar só o que usa (`COPY run.py`, `guess/`, `repository/`); o `.dockerignore` da raiz só tira segredos e arquivos pesados | Ver "Builders" abaixo |
| `venv`, `__pycache__` e afins entrariam na imagem do backend | Resolvido pelo `COPY` explícito e pelo `.dockerignore` novo | `ls -a /app` abaixo |
| Trocar a senha no `.env` com o volume existente quebra a conexão | README: a senha vale só na criação do volume; procedimento com `ALTER USER` | Testado abaixo |
| Upgrade de versão maior podia apagar o volume com backup vazio | README: usuário configurado e conferência do backup antes do `down -v` | Testado abaixo |
| Banco com acesso à internet | Rede `back` com `internal: true` | Testado abaixo |
| Backend como root, stdout com buffer | `USER app`, `PYTHONUNBUFFERED=1` | `id` abaixo |
| Prova do código intacto não cobria todos os arquivos | `--diff-filter=MD` sobre a pasta inteira | Linha de base, acima |

Testes depois das correções (28/11):

- **Builders:** `DOCKER_BUILDKIT=0 docker build` dos dois Dockerfiles funcionou; `/app` do backend
  com `guess repository requirements.txt run.py` nos dois builders, e o frontend com o build do React.
- **Subida do zero:** 5 `healthy`; backend como `uid=10001(app)`; jogo `Correct`; rodízio entre 3
  réplicas.
- **Rede interna:** `wget` de dentro do db → `bad address 'example.com'` (sem saída).
- **Troca de senha** pelo procedimento do README (`ALTER USER` + `.env` + `up -d`): 5 `healthy`, jogo
  `Correct`. Na volta à senha padrão, os 3 backends foram recriados juntos e, por alguns segundos, o
  NGINX registrou `backend could not be resolved` e respondeu 502 (`no live upstreams`) até a
  reconsulta do DNS (`valid=10s`). Depois, 6 de 6 jogos 200. Documentado no README.
- **Backup do upgrade:** `pg_dumpall -U "$POSTGRES_USER"` com `-T` gerou 196 linhas, 0 com CR, com
  `COPY public.game`.

