# Como ativar o ranking global (Supabase)

Leva uns 5 minutos e é gratuito.

## 1. Criar o projeto
1. Entre em https://supabase.com e clique em **Start your project**. Dá para entrar com a conta do GitHub.
2. Clique em **New project**. Nome: `calculo-rapido`. Crie uma senha forte para o banco e guarde (o jogo não usa essa senha). Região: **South America (São Paulo)**.
3. Espere o projeto terminar de ser criado (1 a 2 minutos).

## 2. Criar a tabela e as regras
1. No menu da esquerda, abra **SQL Editor** → **New query**.
2. Cole todo o conteúdo do arquivo `supabase/setup.sql` e clique em **Run**. Deve aparecer "Success".

## 3. Ligar o login anônimo
1. Menu **Authentication** → **Sign In / Providers** (em versões antigas: **Providers**).
2. Ative **Allow anonymous sign-ins** e salve.

Isso deixa cada jogador entrar no ranking sem e-mail nem senha: o navegador dele ganha uma identidade própria.

## 4. Mandar as duas informações
Menu **Project Settings** → **API** (ou **Data API** / **API Keys**). Copie:
- **Project URL**, algo como `https://abcdefgh.supabase.co` (no painel novo fica em **Project Settings → Data API**, ou no botão **Connect** do topo; ela também é `https://` + o "Reference ID" do projeto + `.supabase.co`)
- a chave **anon public** (também chamada de *publishable key*)

Essas duas podem ficar no código do site: são públicas por natureza. Quem protege os dados são as regras do passo 2.

**Nunca** envie nem publique a chave **service_role** (ou *secret key*): ela ignora todas as regras.
