# guess_game com Docker Compose

Trabalho prático da Unidade 1 (Docker) da disciplina Conteinerização e Orquestração com Kubernetes.
O jogo é o [fams/guess_game](https://github.com/fams/guess_game), usado **sem nenhuma alteração no
código-fonte**. Tudo o que está aqui é infraestrutura: imagens, compose e configuração do NGINX.

## URL de acesso

Depois do `docker compose up`: **http://localhost:8080**

(Se a porta 8080 estiver ocupada, defina outra em `FRONTEND_PORT` no `.env`, por exemplo `8081`, e
acesse `http://localhost:8081`.)

## Estrutura do repositório

| Arquivo | O que é |
|---|---|
| `docker-compose.yml` | Define e orquestra os três serviços: `db`, `backend` e `frontend`. |
| `Dockerfile` | Dockerfile do **backend** Python (Flask). |
| `nginx/Dockerfile` | Dockerfile do **frontend** React: compila o React e o serve pelo NGINX. Fica em `nginx/` porque a imagem final é o NGINX, e para não mexer em `frontend/` (código original). |
| `nginx/default.conf` | Configuração do NGINX: serve o React e faz **proxy reverso com balanceamento de carga** entre as réplicas do backend. |
| `nginx/Dockerfile.dockerignore` | O que entra no build do frontend. |
| `.dockerignore` | Exclusões do contexto de build: segredos e arquivos locais pesados. |
| `postgres/01-schema.sql` | Cria a tabela do jogo na primeira subida do banco (ver Decisões). |
| `.env.example` | Variáveis opcionais: versões das imagens, réplicas, porta e credenciais do banco. |
| `docs/decisoes.md` | Registro das decisões e evidências dos testes. |

## Arquitetura

```
 navegador ── http://localhost:8080 ──▶ frontend (NGINX)
                                    │  /        → arquivos do React
                                    │  /api/... → balanceamento round-robin
                    ┌───────────────┼───────────────┐
                    ▼               ▼               ▼
                backend #1      backend #2      backend #3     (Flask, porta 5000 interna)
                    └───────────────┼───────────────┘
                                    ▼
                                db (Postgres 17) ── volume pgdata
```

Redes: `front` (frontend ↔ backend) e `back` (backend ↔ db). Só a porta do NGINX é publicada no host.

## Como instalar e rodar

Pré-requisitos: Docker Engine e Docker Compose v2 (`docker compose version`).

```bash
git clone https://github.com/crystyanalencar/conteinerizacao-kubernetes.git
cd conteinerizacao-kubernetes/trabalho-pratico-u1
docker compose up -d --build
docker compose ps             # aguarde todos ficarem "healthy" (cerca de 30 s)
```

Acesse **http://localhost:8080**.

Não é preciso nenhum preparo: sem `.env`, o compose usa valores padrão (os mesmos do
`.env.example`). Um `docker compose up` simples também funciona: as imagens são construídas na
primeira vez. Para trocar a senha, as versões ou a porta: `cp .env.example .env` e edite o `.env`.

Parar: `docker compose down` (os dados ficam no volume). Apagar também os dados: `docker compose down -v`.

## Como jogar

1. Em http://localhost:8080, clique em **Maker**, digite uma senha e envie. Guarde o **Game ID**.
2. Em **Breaker**, informe o Game ID e tente adivinhar. A cada erro, o jogo diz quantas letras estão na
   posição certa.

## Decisões de design

**Serviços.** Três serviços, um por papel, como pede o enunciado. O `backend` roda em várias réplicas
(`deploy.replicas`, padrão 3) e por isso não tem `container_name` nem `ports`: os dois exigiriam valores
únicos e impediriam as réplicas. O único ponto de entrada é o NGINX.

**Frontend em dois estágios.** O primeiro estágio (`node:18.17.0-alpine`, a versão do projeto) roda
`npm ci` e `npm run build`. O segundo (`nginx:1.28-alpine`) recebe só a pasta `build/`. A imagem final
não leva Node nem `node_modules` (cerca de 94 MB). O React lê `REACT_APP_BACKEND_URL` **durante o
build**, e o valor é gravado no JavaScript, então ele entra como argumento de build (`/api`), não como
variável de execução.

**Proxy reverso e balanceamento.** O React chama `/api/create` e `/api/guess/<id>` na mesma origem da
página. O NGINX repassa `/api/` para o `upstream` `backend:5000`, tirando o prefixo `/api`. O nome
`backend` resolve, pelo DNS interno do Docker, para um IP por réplica, e o NGINX distribui as
requisições em **round-robin**. Com `resolver 127.0.0.11 valid=10s` e `server backend:5000 resolve`,
o NGINX reconsulta o DNS a cada 10 s: réplicas novas (`--scale`) ou recriadas (IP novo) entram no
rodízio **sem reiniciar o NGINX**. Se uma réplica cai, o NGINX a tira do rodízio e repete em outra
a requisição cuja conexão foi recusada, inclusive POST, porque nada chegou a ser enviado. A exceção
é uma jogada (POST) que já estava sendo processada pela réplica no instante exato da queda: essa
recebe 502, e o NGINX não a repete de propósito, para não executar duas vezes algo que grava (um
`/create` repetido criaria dois jogos). Toda resposta da API traz o cabeçalho `X-Upstream`, com a
réplica que atendeu.

**Volume.** O Postgres grava em `pgdata`, um **volume nomeado** e separado do contêiner. Ele sobrevive a
`docker compose down` e à troca da imagem do banco, e não depende de pastas ou permissões do host. Só
`down -v` apaga.

**Redes.** `front` liga o NGINX aos backends; `back` liga os backends ao banco. O NGINX não alcança o
Postgres, e o banco não tem porta publicada no host. A rede `back` é `internal: true`: o banco também
não tem saída para a internet. Cada serviço só enxerga o que precisa.

**Imagem do backend.** O Dockerfile copia só o que o backend usa (`run.py`, `guess/`,
`repository/`, `requirements.txt`), em lista explícita, e roda com um usuário sem privilégios
(`USER app`). Os dois Dockerfiles partem da mesma pasta, e o build funciona tanto com o BuildKit
(padrão) quanto com o builder clássico.

**Reinício automático.** Todos os serviços têm `restart: unless-stopped`: se o processo morre, o Docker
religa o contêiner, e o mesmo vale quando o Docker ou a máquina reiniciam. Um `docker compose stop` (ou
`docker stop`/`docker kill`) é parada manual e é respeitado.

**Healthchecks e ordem de subida.** O backend conecta no banco ao iniciar e encerra se não conseguir,
então ele só sobe com o `db` *healthy* (`pg_isready`). O NGINX só sobe com o backend *healthy* (rota
`/health`, testada com o Python da própria imagem, que não tem `curl`).

**Tabela criada pelo banco.** O backend cria a tabela `game` ao iniciar (`CREATE TABLE IF NOT EXISTS`).
Com 3 réplicas subindo ao mesmo tempo num banco vazio, esse comando concorrente falha numa delas
(`duplicate key value violates unique constraint "pg_type_typname_nsp_index"`). Para evitar isso, o
`postgres/01-schema.sql` cria a mesma tabela na primeira inicialização do banco, antes de os backends
subirem. O código do jogo continua igual.

**Conexão do backend com o banco.** O backend abre **uma conexão** com o Postgres ao iniciar e não a
refaz. Com `depends_on: db: restart: true`, todo `docker compose restart db` ou atualização do banco
reinicia os backends, que reconectam. Ver Limitações para o caso de o banco cair sozinho.

**Configuração e segredos.** Toda variável tem valor padrão no compose, para o projeto subir com um
comando só, sem preparo. A senha padrão (`guess-dev-senha`) serve para avaliação e desenvolvimento;
em uso real, ela é trocada no `.env`, que não vai para o git (`.gitignore` da raiz). O banco não tem
porta publicada, então a senha padrão só vale dentro da rede interna `back`.

**Porta 8080.** O NGINX é publicado na 8080 do host, e não na 80, para evitar conflito com outro
servidor web na máquina e a restrição de portas abaixo de 1024 do Docker sem root.

## Variáveis (`.env`, opcional)

| Variável | Padrão | Uso |
|---|---|---|
| `BACKEND_TAG` | `1.0` | Versão da imagem `guess-backend`. |
| `FRONTEND_TAG` | `1.0` | Versão da imagem `guess-frontend`. |
| `POSTGRES_TAG` | `17-alpine` | Versão da imagem oficial `postgres`. |
| `BACKEND_REPLICAS` | `3` | Número de réplicas do backend. |
| `FRONTEND_PORT` | `8080` | Porta do host para o NGINX. |
| `POSTGRES_DB` / `POSTGRES_USER` | `guess` | Banco e usuário. |
| `POSTGRES_PASSWORD` | `guess-dev-senha` | Senha do banco, usada pelo Postgres e pelo backend. Troque em uso real. |

> **Senha, usuário e nome do banco valem só na criação do volume.** O Postgres lê `POSTGRES_*` apenas
> na primeira subida, com o volume `pgdata` vazio. Trocar a senha no `.env` depois disso faz os
> backends usarem a senha nova num banco que ainda tem a antiga, e eles não conseguem conectar. Para
> trocar a senha com o volume existente:
>
> 1. `docker compose exec db psql -U guess -d guess -c "ALTER USER guess PASSWORD 'nova-senha'"`
>    (com outro `POSTGRES_USER`/`POSTGRES_DB`, troque os dois `guess` e o `-d`)
> 2. No `.env`: `POSTGRES_PASSWORD=nova-senha`
> 3. `docker compose up -d` (recria os backends com a senha nova)
>
> Se os dados podem ser descartados, `docker compose down -v` e `up -d` recriam o banco já com a
> senha nova.

## Como atualizar cada componente

Cada componente é atualizado trocando **só a versão da imagem** no `.env` (crie com
`cp .env.example .env` se ainda não existir). Nenhum arquivo de código
muda.

**Backend** (ex.: nova versão `1.1`):

```bash
# no .env: BACKEND_TAG=1.1
docker compose up -d --build --no-deps backend
```

O compose gera `guess-backend:1.1` e recria só as réplicas do backend. O `--no-deps` evita recriar o
NGINX junto, e o NGINX encontra os IPs novos sozinho em até 10 s. Como todas as réplicas são
recriadas juntas, nesse intervalo a API pode responder 502 (a página continua no ar).

**Voltar para a versão anterior (rollback):** `BACKEND_TAG=1.0` no `.env` e o comando **sem**
`--build`:

```bash
docker compose up -d --no-deps backend
```

A imagem `guess-backend:1.0` continua no disco e é reaproveitada. Com `--build`, o compose
reconstruiria o código atual com o nome `1.0`, sobrescrevendo a versão antiga. Regra: `--build` só
para criar uma tag nova, nunca para voltar a uma que já existe.

**Frontend** (ex.: `1.1`):

```bash
# no .env: FRONTEND_TAG=1.1
docker compose up -d --build --no-deps frontend
```

Rollback igual ao do backend: tag anterior no `.env` e `docker compose up -d --no-deps frontend`,
sem `--build`. A versão do NGINX também é um argumento do build (`NGINX_VERSION` em
`nginx/Dockerfile`).

**Banco**:

```bash
# no .env: POSTGRES_TAG=17.12-alpine (ou outra versão 17.x)
docker compose up -d
```

O compose baixa a imagem nova, recria o `db` com o **mesmo volume** e reinicia os backends para
reconectarem. Os dados permanecem. Aqui não se usa `--no-deps`, justamente para os backends serem
reiniciados.

> **Versão maior do Postgres (17 → 18):** o formato dos arquivos de dados muda entre versões maiores, e
> o Postgres novo não abre o volume antigo. Trocar a tag só serve dentro da mesma versão maior. Para
> mudar de maior:
>
> 1. Backup, com o usuário configurado (o `-T` evita CRLF no arquivo):
>    `docker compose exec -T db sh -c 'pg_dumpall -U "$POSTGRES_USER"' > backup.sql`
> 2. **Conferir o backup antes de apagar qualquer coisa:**
>    `grep -q 'COPY public.game' backup.sql && echo backup ok`. Sem `backup ok`, pare aqui.
> 3. `docker compose down -v` (apaga o volume antigo).
> 4. Trocar `POSTGRES_TAG` (ex.: `18-alpine`). **A partir do 18**, a imagem oficial guarda os dados em
>    `/var/lib/postgresql/<versão>/docker` e não sobe com o volume montado em
>    `/var/lib/postgresql/data`: no `docker-compose.yml`, troque a montagem para
>    `pgdata:/var/lib/postgresql`.
> 5. `docker compose up -d db`
> 6. Restaurar: `docker compose exec -T db sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < backup.sql`
>    (avisos de "already exists" para o usuário e a tabela são esperados: o `01-schema.sql` já os
>    criou).
> 7. `docker compose up -d`

## Como verificar

```bash
# Balanceamento: cada requisição atendida por uma réplica diferente
for i in $(seq 6); do curl -s -D - -o /dev/null http://localhost:8080/api/health | grep -i x-upstream; done

# Resiliência: derrubar uma réplica (o processo morre como numa falha real)
docker compose exec --index 2 backend sh -c 'kill -INT 1'
docker compose ps backend       # a réplica volta sozinha; o tráfego segue nas outras

# Escala sem reiniciar o NGINX
docker compose up -d --scale backend=5 --no-recreate

# Persistência: o jogo criado continua depois de derrubar e subir tudo
docker compose down && docker compose up -d
```

Observação: `docker kill`/`docker stop` contam como parada **manual**, e o `restart: unless-stopped`
não religa nesse caso, de propósito. Para simular uma falha, use o `kill -INT 1` acima.

Resultados dos testes em [`docs/decisoes.md`](docs/decisoes.md).

## Limitações conhecidas

- **Banco caindo sozinho:** se o Postgres cair e for religado pelo `restart`, sem passar pelo compose,
  os backends ficam com a conexão antiga. O `/health` continua 200 (ele não consulta o banco), e
  `docker compose ps` mostra tudo `healthy`, mas as jogadas retornam 500. Recuperação: `docker compose restart backend`. A correção definitiva
  (reconectar) é no código do jogo, que está fora do escopo.
- **Cabeçalho `X-Upstream`:** expõe o IP interno da réplica que atendeu. Ele existe para demonstrar
  o balanceamento; fora da avaliação, a linha `add_header X-Upstream` sai do `nginx/default.conf`.
- **Senha no log:** o backend imprime a configuração ao iniciar (`print(app.config)`), senha inclusa.
  Vem do código original.
- **Servidor de desenvolvimento:** o backend roda com `flask run`. Em produção, o indicado seria um
  servidor WSGI (ex.: `gunicorn`), trocando só o `CMD` do Dockerfile.
- **Dependências sem versão fixa:** o `requirements.txt` original não fixa as versões do
  OpenTelemetry, então um build feito meses depois pode instalar versões mais novas. Fixar exigiria
  alterar arquivo do projeto original, o que o trabalho não permite.

---

# README original do projeto

# Jogo de Adivinhação com Flask

Este é um simples jogo de adivinhação desenvolvido utilizando o framework Flask. O jogador deve adivinhar uma senha criada aleatoriamente, e o sistema fornecerá feedback sobre o número de letras corretas e suas respectivas posições.

## Funcionalidades

- Criação de um novo jogo com uma senha fornecida pelo usuário.
- Adivinhe a senha e receba feedback se as letras estão corretas e/ou em posições corretas.
- As senhas são armazenadas  utilizando base64.
- As adivinhações incorretas retornam uma mensagem com dicas.
  
## Requisitos

- Python 3.8+ - 3.12
- Flask
- Um banco de dados local (ou um mecanismo de armazenamento configurado em `current_app.db`)
- node 18.17.0

## Instalação

1. Clone o repositório:

   ```bash
   git clone https://github.com/fams/guess_game.git
   cd guess-game
   ```

2. Crie um ambiente virtual e ative-o:

   ```bash
   python3 -m venv venv
   source venv/bin/activate  # Linux/Mac
   venv\Scripts\activate  # Windows
   ```

3. Instale as dependências:

   ```bash
   pip install -r requirements.txt
   ```

4. Configure o banco de dados com as variáveis de ambiente no arquivo start-backend.sh
    1. Para sqlite

        ```bash
            export FLASK_APP="run.py"
            export FLASK_DB_TYPE="sqlite"            # Use SQLITE
            export FLASK_DB_PATH="caminho/db.sqlite" # caminho do banco
        ```

    2. Para Postgres

        ```bash
            export FLASK_APP="run.py"
            export FLASK_DB_TYPE="postgres"       # Use postgres
            export FLASK_DB_USER="postgres"       # Usuário do banco
            export FLASK_DB_NAME="postgres"       # Nome do Banco
            export FLASK_DB_PASSWORD="secretpass" # Senha do banco
            export FLASK_DB_HOST="localhost"      # Hostname
            export FLASK_DB_PORT="5432"           # Porta
        ```

    3. Para DynamoDB

        ```bash
        export FLASK_APP="run.py"
        export FLASK_DB_TYPE="dynamodb"       # Use postgres
        export AWS_DEFAULT_REGION="us-east-1" # AWS region
        export AWS_ACCESS_KEY_ID="FAKEACCESSKEY123456" 
        export AWS_SECRET_ACCESS_KEY="FakeSecretAccessKey987654321"
        export AWS_SESSION_TOKEN="FakeSessionTokenABCDEFGHIJKLMNOPQRSTUVXYZ1234567890"
        ```

5. Execute o backend

   ```bash
   ./start-backend.sh &
   ```

6. Cuidado! verifique se o seu linux está lendo o arquivo .sh com fim de linha do windows CRLF. Para verificar utilize o vim -b start-backend.sh

## Frontend
No diretorio de frontend

1. Instale o node com o nvm. Se não tiver o nvm instalado, siga o [tutorial](https://github.com/nvm-sh/nvm?tab=readme-ov-file#installing-and-updating)

    ```bash
    nvm install 18.17.0
    nvm use 18.17.0
    # Habilite o yarn
    corepack enable
    ```

2. Instale as dependências do node com o npm:

    ```bash
    npm install
    ```

3. Exporte a url onde está executando o backend e execute o backend.

   ```bash
    export REACT_APP_BACKEND_URL=http://localhost:5000
    yarn start
   ```

## Como Jogar

### 1. Criar um novo jogo

Acesse a url do frontend http://localhost:3000

Digite uma frase secreta

Envie

Salve o game-id


### 2. Adivinhar a senha

Acesse a url do frontend http://localhost:3000

Vá para o endponint breaker

entre com o game_id que foi gerado pelo Creator

Tente adivinhar

## Estrutura do Código

### Rotas:

- **`/create`**: Cria um novo jogo. Armazena a senha codificada em base64 e retorna um `game_id`.
- **`/guess/<game_id>`**: Permite ao usuário adivinhar a senha. Compara a adivinhação com a senha armazenada e retorna o resultado.

### Classes Importantes:

- **`Guess`**: Classe responsável por gerenciar a lógica de comparação entre a senha e a tentativa do jogador.
- **`WrongAttempt`**: Exceção personalizada que é levantada quando a tentativa está incorreta.



## Melhorias Futuras

- Implementar autenticação de usuário para salvar e carregar jogos.
- Adicionar limite de tentativas.
- Melhorar a interface de feedback para as tentativas de adivinhação.

## Licença

Este projeto está licenciado sob a [MIT License](LICENSE).

