# Encurtador de Links

API para encurtar URLs. Cada link gerado recebe um código curto, que é um número sequencial convertido para base62. Ao ser acessado, redireciona para a URL original e registra o clique (IP e user agent). Os links podem ser listados com paginação e removidos sem perder o histórico de acessos.

## Stack

- **NestJS** (Node 22, TypeScript)
- **TypeORM**
- **PostgreSQL 17**
- **dbmate** (migrations em SQL)
- **Docker Compose**
- **Traefik v3** (reverse proxy)

## Arquitetura

```mermaid
flowchart LR
    B[Navegador] -->|HTTP :80| T[Traefik]
    T -->|:3000| A[API NestJS]
    A --> P[(PostgreSQL)]
    M[migrate<br/>dbmate] -->|aplica migrations| P
    M -. termina antes da API subir .-> A
```

- O container `migrate` roda `dbmate up` e encerra. A API só sobe depois que ele termina com sucesso (`depends_on` com `service_completed_successfully`). Os dois esperam o healthcheck do Postgres.
- **Roteamento dinâmico:** o Traefik lê o socket do Docker e descobre a API pelas labels do serviço `api` no `docker-compose.yml`. Não existe um arquivo de rotas no Traefik: a regra `Host(\`fontes.encurtador\`)` e a porta interna (3000) ficam declaradas no próprio container.
- **O redirect não precisa de uma rota por link:** o Traefik manda todas as requisições do domínio para a API. Quem resolve o `short_code` é a API, que procura o código no banco na rota `GET /:short_code`.
- A API não publica porta no host. O único caminho até ela é pelo Traefik.

## Decisões técnicas

- **Código curto por sequence + base62:** cada link pega o próximo número da sequence `links_shorts_code_seq` (`nextval()`, que começa em 14.000.000) e o converte para base62. Como o `nextval()` é atômico e nunca repete, não há colisão, e a API não precisa consultar o banco nem tentar de novo. O trade-off é que os códigos são previsíveis (`WK2s`, `WK2t`, ...).
- **Sem deduplicação de URLs:** encurtar a mesma URL duas vezes gera dois links, cada um com seu próprio contador e histórico de acessos.
- **Redirect com 302, e não 301:** o 301 fica em cache no navegador, e os cliques seguintes não chegariam à API para serem contados.
- **Incremento atômico do `click_count`:** `UPDATE ... SET click_count = click_count + 1`, na mesma transação do registro em `access`, para que cliques simultâneos não se sobrescrevam.
- **Soft delete:** remover um link preenche `excluido_em` em vez de apagar a linha, preservando o histórico em `access`.
- **`trust proxy` atrás do Traefik:** o Express lê o IP real do cliente do `X-Forwarded-For`. É seguro porque a API não publica porta, então só o Traefik chega até ela.

## Como rodar localmente

### Pré-requisitos

- Docker
- Docker Compose

### 1. Variáveis de ambiente

```bash
cp .env.example .env
```

Para rodar com Docker, ajuste a `BASE_URL` no `.env`. Ela é usada para montar a `short_url` devolvida pela API, e a API não fica exposta em `localhost:3000` dentro do Compose:

```bash
BASE_URL=http://fontes.encurtador
```

O `DB_HOST` do `.env` é sobrescrito pelo Compose (`DB_HOST: db`), então não precisa mudar.

### 2. Arquivo hosts

O Traefik roteia pelo domínio `fontes.encurtador`, então ele precisa apontar para a sua máquina. Adicione esta linha ao arquivo hosts:

```text
127.0.0.1 fontes.encurtador
```

**Windows:** edite `C:\Windows\System32\drivers\etc\hosts` com um editor aberto como administrador.

**Linux / WSL:** edite `/etc/hosts`:

```bash
echo "127.0.0.1 fontes.encurtador" | sudo tee -a /etc/hosts
```

O `sudo echo ... >> /etc/hosts` não funciona: quem faz o redirecionamento `>>` é o seu shell, que roda sem privilégio. Com o `tee`, quem escreve no arquivo é um processo rodando com `sudo`. O `-a` (append) adiciona a linha no final em vez de sobrescrever o arquivo.

No WSL, o navegador roda no Windows e usa o hosts do Windows. O `/etc/hosts` do WSL só vale para comandos rodados dentro do WSL, como o `curl`. Por padrão, o WSL gera o `/etc/hosts` a partir do hosts do Windows quando inicia, então editar o do Windows e rodar `wsl --shutdown` também resolve.

### 3. Subir os containers

```bash
docker compose up -d --build
```

### 4. Acessar

- API: http://fontes.encurtador
- Dashboard do Traefik: http://localhost:8080

## Endpoints

| Método | Rota | Descrição | Resposta |
|---|---|---|---|
| `POST` | `/api/shorten` | Cria um link curto | `201` `{ "short_url", "original_url" }` |
| `GET` | `/:short_code` | Redireciona para a URL original e registra o acesso | `302` com header `Location` |
| `GET` | `/api/links?page=1&limit=10` | Lista os links, do mais recente para o mais antigo | `200` `{ "data": [...], "meta": {...} }` |
| `DELETE` | `/api/links/:short_code` | Remove o link (soft delete) | `200` `{ "message": "Link deleted successfully" }` |
| `GET` | `/api/health` | Health check | `200` `{ "status": "ok" }` |

Se o código não existe ou o link foi removido, `GET /:short_code` e `DELETE /api/links/:short_code` respondem `404`.

### Criar link

A `url` precisa começar com `http://` ou `https://`. Se não começar, a resposta é `400`.

```bash
curl -X POST http://fontes.encurtador/api/shorten \
  -H "Content-Type: application/json" \
  -d '{"url": "https://youtube.com"}'
```

```json
{
  "short_url": "http://fontes.encurtador/WK2s",
  "original_url": "https://youtube.com"
}
```

### Redirecionar

```bash
curl -i http://fontes.encurtador/WK2s
```

```text
HTTP/1.1 302 Found
Location: https://youtube.com
```

### Listar links

`page` começa em 1 e `limit` vai de 1 a 50. Os padrões são `page=1` e `limit=10`. Links removidos não aparecem.

```bash
curl "http://fontes.encurtador/api/links?page=1&limit=10"
```

```json
{
  "data": [
    {
      "original_link": "https://youtube.com",
      "short_code": "WK2s",
      "clicks": 1
    }
  ],
  "meta": {
    "page": 1,
    "limit": 10,
    "total_items": 1,
    "total_pages": 1
  }
}
```

### Remover link

```bash
curl -X DELETE http://fontes.encurtador/api/links/WK2s
```

```json
{
  "message": "Link deleted successfully"
}
```

### Health check

```bash
curl http://fontes.encurtador/api/health
```

```json
{
  "status": "ok"
}
```

## Modelo de dados

Definido em `db/migrations/20261106203711_new_table.sql` (tabelas) e `db/migrations/20261109231234_start_sequence.sql` (sequence do código curto).

### `links`

| Coluna | Tipo | Constraints |
|---|---|---|
| `id` | `integer` | `PRIMARY KEY`, `GENERATED ALWAYS AS IDENTITY` |
| `original_link` | `text` | `NOT NULL` |
| `short_code` | `text` | `UNIQUE`, `NOT NULL` |
| `click_count` | `integer` | `NOT NULL`, `DEFAULT 0` |
| `created_at` | `timestamptz` | `NOT NULL`, `DEFAULT now()` |
| `excluido_em` | `timestamptz` | nulo enquanto o link está ativo |

### `access`

| Coluna | Tipo | Constraints |
|---|---|---|
| `id` | `integer` | `PRIMARY KEY`, `GENERATED ALWAYS AS IDENTITY` |
| `user_agent` | `text` | aceita nulo |
| `ip_address` | `inet` | `NOT NULL` |
| `link_id` | `integer` | `NOT NULL`, `REFERENCES links(id) ON DELETE RESTRICT` |
| `created_at` | `timestamptz` | `NOT NULL`, `DEFAULT now()` |

Índice: `idx_access_link_id` em `access (link_id)`.

```sql
CREATE TABLE links (
    id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    original_link text NOT NULL,
    short_code text UNIQUE NOT NULL,
    click_count integer NOT NULL DEFAULT 0,
    created_at timestamptz NOT NULL DEFAULT now(),
    excluido_em timestamptz
);

CREATE TABLE access (
    id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_agent text,
    ip_address inet NOT NULL,
    link_id integer NOT NULL REFERENCES links(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_access_link_id ON access (link_id);
```

### `links_shorts_code_seq`

Sequence usada para gerar o `short_code`. Começa em 14.000.000.

```sql
CREATE SEQUENCE links_shorts_code_seq START WITH 14000000;
```

## Desafio

Projeto feito como solução do [Desafio #8: Encurtador de Links](https://racoelho.com.br/listas/desafios/encurtador-de-links), do racoelho.
