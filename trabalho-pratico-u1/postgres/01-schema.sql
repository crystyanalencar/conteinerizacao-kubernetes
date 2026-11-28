-- Executado pela imagem oficial do Postgres só na primeira inicialização (volume vazio).
--
-- Por que existe: o backend cria esta tabela ao iniciar (repository/postgres.py), mas com
-- várias réplicas subindo juntas o CREATE TABLE IF NOT EXISTS concorrente falha em uma delas
-- ("duplicate key value violates unique constraint pg_type_typname_nsp_index") e ela cai.
-- Com a tabela já criada aqui, o comando do backend vira uma checagem sem efeito.
--
-- Mesma definição de repository/postgres.py (o código do jogo não é alterado).
CREATE TABLE IF NOT EXISTS game (
    game_id TEXT PRIMARY KEY,
    password TEXT,
    attempts INTEGER
);
