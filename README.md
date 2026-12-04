# SnipeItSync
# Sincronizador de Ativos Windows para Snipe-IT (Versão Básica / Testes)

Script em PowerShell para coletar informações de hardware, empresa proprietária e usuário logado em estações Windows e sincronizar automaticamente com a API do **Snipe-IT**, sem necessidade de instalar agentes de terceiros.

---

## ⚠️ Avisos Importantes (Leia Antes de Usar)

> **🔒 Segurança da Chave de API:**
> Esta é uma **versão básica feita apenas para testes e validação**. Nela, a chave da API (`$ApiToken`) está declarada diretamente dentro do código. **Nunca suba sua chave real para o repositório** e, caso utilize em ambiente produtivo, remova o token do script e armazene-o em um local seguro com criptografia (ex.: *Windows Credential Manager*, *DPAPI / Export-Clixml*, cofre de segredos ou variáveis seguras da ferramenta de automação/RMM).

> **🤖 Código Gerado com Apoio de IA:**
> Este código foi desenvolvido com o apoio de Inteligência Artificial. **Sempre revise, entenda e teste o script em ambiente de homologação** antes de executá-lo em produção — nunca confie cegamente na entrega sem revisão técnica.

> **⚡ Comportamento de Transferência (Check-in / Checkout) nesta Versão Básica:**
> Na lógica atual deste script de teste, se o ativo já estiver vinculado a outro usuário no Snipe-IT, ele realiza automaticamente o **check-in** do usuário anterior e o **checkout** para o usuário logado no momento (inclusive contas locais ou de suporte, caso não sejam filtradas). Avalie se esse comportamento atende à política da sua operação antes de implantar.

---

## 📋 O que o Script Faz

1. **Teste de Conectividade TCP:** Verifica se o servidor e a porta do Snipe-IT estão acessíveis antes de iniciar as requisições.
2. **Coleta de Inventário Local (WMI / CIM e Registro):**
   * Hostname (`$env:COMPUTERNAME`)
   * Número de Série da BIOS (`Win32_BIOS`)
   * Fabricante e Modelo (`Win32_ComputerSystem`)
   * Proprietário Registrado do Windows (`RegisteredOwner`) para vincular à **Empresa Proprietária** no Snipe-IT.
3. **Consulta ao Active Directory (AD):** Busca o usuário logado (`sAMAccountName`) para obter nome completo (`displayName`) e e-mail (`mail` / `userPrincipalName`).
4. **Cadastro / Atualização no Snipe-IT:**
   * Cria automaticamente a **Empresa**, o **Fabricante** e o **Modelo** caso ainda não existam na base.
   * Busca o ativo pelo **Serial**: se existir, atualiza os dados; se não existir, cria um novo registro utilizando o serial como base da `asset_tag` (adicionando sufixo `-1`, `-2`, etc., caso a tag já esteja em uso).
5. **Vinculação ao Usuário (Checkout):** Localiza o usuário correspondente no Snipe-IT (por e-mail, login ou nome) e realiza o checkout do equipamento.

---

## ⚙️ Pré-requisitos

* **Sistema Operacional:** Windows 10 / 11 ou Windows Server com PowerShell 5.1+.
* **Rede:** Acesso HTTP/HTTPS ao servidor Snipe-IT e acesso LDAP ao Active Directory (para resolução de dados do usuário).
* **Permissões na API do Snipe-IT:** Token de API gerado em um usuário com permissão de leitura/escrita em **Ativos**, **Modelos**, **Fabricantes**, **Empresas** e leitura em **Usuários**.

---

## 🚀 Como Configurar e Testar

1. Baixe ou copie o script (ex.: `Sync-SnipeIt.ps1`).
2. Edite o bloco de configuração no início do arquivo:

```powershell
$SnipeBaseUrl      = "https://seu-servidor-snipeit"
$ApiToken          = "SEU_TOKEN_DE_TESTE"
$InternalCheckHost = "seu-servidor-snipeit"
$InternalCheckPort = 443 # ou 80 / 8080 conforme seu ambiente

$DefaultStatusId   = 2   # ID do Status padrão para novos ativos (ex.: 2 = Ready to Deploy)
$DefaultCategoryId = 2   # ID da Categoria padrão para novos modelos (ex.: 2 = Computadores)

$EmpresaPadraoFallback = "" # Opcional: nome da empresa caso RegisteredOwner esteja vazio
