# conteinerizacao-kubernetes

Repositório da disciplina Conteinerização e Orquestração com Kubernetes (PUC Minas).

## Trabalho prático da Unidade 1 (Docker Compose)

O trabalho fica na pasta [`trabalho-pratico-u1/`](trabalho-pratico-u1/), e o
`docker-compose.yml` está dentro dela. Os comandos `docker compose` devem ser
rodados a partir dessa pasta, e não da raiz.

```bash
git clone https://github.com/crystyanalencar/conteinerizacao-kubernetes.git
cd conteinerizacao-kubernetes/trabalho-pratico-u1
docker compose up -d --build
```

Acesso: **http://localhost:8080**

A documentação completa está no [README da pasta](trabalho-pratico-u1/README.md):
arquitetura, decisões de design, como atualizar cada componente, como verificar e
limitações conhecidas.
