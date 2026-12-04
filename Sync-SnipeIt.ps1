# ==============================================================================
# CONFIGURAÇÕES DO AMBIENTE (MODO DEBUG / VALIDAÇÃO)
# ==============================================================================
$SnipeBaseUrl      = "YOUR_HOST_SERVER+PORT"
$ApiToken          = "API_KEY"
$InternalCheckHost = "YOUR_HOST_SERVER"
$InternalCheckPort = 8080

$DefaultStatusId   = 2   # ID do Status padrão para novos ativos (ex: 2 = Ready to Deploy)
$DefaultCategoryId = 2   # ID da Categoria padrão para novos modelos (ex: 2 = Computadores)

# Caso o campo "Proprietário registrado" esteja vazio no computador, usa este valor padrão (opcional)
$EmpresaPadraoFallback = ""

# ==============================================================================
# INÍCIO DO DIAGNÓSTICO
# ==============================================================================
$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

Write-Host "=== INICIANDO TESTE DE SINCRONIZACAO SNIPE-IT ===" -ForegroundColor Cyan

# 1. Teste de Conexão TCP (Rede Interna)
Write-Host "`n[1/5] Testando conectividade TCP com ${InternalCheckHost}:${InternalCheckPort}..." -ForegroundColor Yellow
$TcpClient = New-Object System.Net.Sockets.TcpClient
$ConnectAsync = $TcpClient.BeginConnect($InternalCheckHost, $InternalCheckPort, $null, $null)
$Wait = $ConnectAsync.AsyncWaitHandle.WaitOne(3000, $false)

if (-not $Wait -or -not $TcpClient.Connected) {
    $TcpClient.Close()
    Write-Host "[ERRO] Nao foi possivel conectar em ${InternalCheckHost}:${InternalCheckPort}. Verifique rede, VPN ou Firewall." -ForegroundColor Red
    exit 1
}
$TcpClient.Close()
Write-Host "[OK] Porta acessivel!" -ForegroundColor Green

# 2. Coleta Local do Notebook (Hostname, Serial, Proprietário Registrado) e Usuário
Write-Host "`n[2/5] Coletando dados do notebook..." -ForegroundColor Yellow
$Bios   = Get-CimInstance -ClassName Win32_BIOS
$System = Get-CimInstance -ClassName Win32_ComputerSystem
$OS     = Get-CimInstance -ClassName Win32_OperatingSystem

$Serial       = $Bios.SerialNumber.Trim().ToUpper()
$Manufacturer = $System.Manufacturer.Trim().ToUpper()
$ModelName    = $System.Model.Trim().ToUpper()
$Hostname     = $env:COMPUTERNAME.Trim().ToUpper()

# Lê o campo exato "Proprietário registrado:" (mesmo exibido no systeminfo)
$RegisteredOwner = ""
if (-not [string]::IsNullOrWhiteSpace($OS.RegisteredUser)) {
    $RegisteredOwner = $OS.RegisteredUser.Trim().ToUpper()
} else {
    $RegKey = Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -Name "RegisteredOwner" -ErrorAction SilentlyContinue
    if ($RegKey -and -not [string]::IsNullOrWhiteSpace($RegKey.RegisteredOwner)) {
        $RegisteredOwner = $RegKey.RegisteredOwner.Trim().ToUpper()
    }
}

# Define a empresa proprietária a partir do Proprietário registrado
$TargetCompanyName = if (-not [string]::IsNullOrWhiteSpace($RegisteredOwner)) {
    $RegisteredOwner
} else {
    $EmpresaPadraoFallback.Trim().ToUpper()
}

# Coleta o usuário logado no notebook para o Checkout
$RawUserName  = $System.UserName
if ([string]::IsNullOrWhiteSpace($RawUserName)) { $RawUserName = "$env:USERDOMAIN\$env:USERNAME" }
$SamAccount   = if ($RawUserName.Contains("\")) { $RawUserName.Split("\")[1] } else { $RawUserName }
$SamAccount   = $SamAccount.Trim()

$FullName  = ""
$UserEmail = ""

try {
    $Searcher = [adsisearcher]"(&(objectCategory=person)(objectClass=user)(sAMAccountName=$SamAccount))"
    $Searcher.PropertiesToLoad.AddRange(@("displayname", "mail", "userprincipalname"))
    $AdResult = $Searcher.FindOne()

    if ($AdResult) {
        if ($AdResult.Properties["displayname"].Count -gt 0) {
            $FullName = $AdResult.Properties["displayname"][0].ToString().Trim().ToUpper()
        }
        if ($AdResult.Properties["mail"].Count -gt 0) {
            $UserEmail = $AdResult.Properties["mail"][0].ToString().Trim()
        } elseif ($AdResult.Properties["userprincipalname"].Count -gt 0) {
            $UserEmail = $AdResult.Properties["userprincipalname"][0].ToString().Trim()
        }
    }
} catch {
    Write-Host "[AVISO] Falha ao consultar AD para '$SamAccount': $($_.Exception.Message)" -ForegroundColor DarkYellow
}

Write-Host "  -> Hostname:                $Hostname"
Write-Host "  -> Serial:                  $Serial"
Write-Host "  -> Fabricante / Modelo:     $Manufacturer | $ModelName"
Write-Host "  -> Proprietario Registrado: $TargetCompanyName"
Write-Host "  -> Usuario:                 $($SamAccount.ToUpper()) | Nome: $FullName | Email: $UserEmail"

if ([string]::IsNullOrWhiteSpace($Serial) -or $Serial -match "O\.E\.M\.|DEFAULT|SYSTEM SERIAL") {
    Write-Host "[ERRO] Serial invalido ou generico detectado: '$Serial'" -ForegroundColor Red
    exit 1
}

# ==============================================================================
# FUNÇÕES AUXILIARES DA API
# ==============================================================================
$ApiUrl = "$SnipeBaseUrl/api/v1"
$Headers = @{
    "Authorization" = "Bearer $ApiToken"
    "Accept"        = "application/json"
    "Content-Type"  = "application/json"
}

function Get-UniqueAssetTag {
    param ([string]$BaseTag)

    $CandidateTag = $BaseTag.ToUpper()
    $Counter = 1

    while ($true) {
        $TagCheck = Invoke-RestMethod -Uri "$ApiUrl/hardware/bytag/$([uri]::EscapeDataString($CandidateTag))" -Headers $Headers -Method Get
        if (-not $TagCheck.total -or $TagCheck.total -eq 0) {
            return $CandidateTag
        }
        $CandidateTag = "$($BaseTag.ToUpper())-$Counter"
        $Counter++
    }
}

function Get-OrCreateCompanyId {
    param ([string]$NameToFind)

    if ([string]::IsNullOrWhiteSpace($NameToFind)) { return $null }

    $CompSearch = Invoke-RestMethod -Uri "$ApiUrl/companies?search=$([uri]::EscapeDataString($NameToFind))" -Headers $Headers -Method Get
    if ($CompSearch.total -gt 0) {
        $ExactComp = $CompSearch.rows | Where-Object { $_.name.Trim().ToUpper() -eq $NameToFind.ToUpper() } | Select-Object -First 1
        if ($ExactComp) { return $ExactComp.id }
        return $CompSearch.rows[0].id
    } else {
        Write-Host "[INFO] Empresa '$NameToFind' nao encontrada. Criando no Snipe-IT..." -ForegroundColor Cyan
        $NewComp = Invoke-RestMethod -Uri "$ApiUrl/companies" -Headers $Headers -Method Post -Body (@{ name = $NameToFind.ToUpper() } | ConvertTo-Json)
        if ($NewComp.status -eq "error") { throw "API recusou criar empresa: $($NewComp.messages | ConvertTo-Json -Compress)" }
        return $NewComp.payload.id
    }
}

# ==============================================================================
# EXECUÇÃO NA API
# ==============================================================================
try {
    # 3. Resolve Empresa Proprietária e Modelo/Fabricante
    Write-Host "`n[3/5] Resolvendo Empresa Proprietaria e Modelo..." -ForegroundColor Yellow
    $CompanyId = Get-OrCreateCompanyId -NameToFind $TargetCompanyName
    if ($CompanyId) {
        Write-Host "[OK] Empresa proprietaria vinculada! ID: $CompanyId ($TargetCompanyName)" -ForegroundColor Green
    } else {
        Write-Host "[AVISO] Proprietario registrado vazio na maquina. Ativo sera salvo sem empresa." -ForegroundColor DarkYellow
    }

    $SearchModel = Invoke-RestMethod -Uri "$ApiUrl/models?search=$([uri]::EscapeDataString($ModelName))" -Headers $Headers -Method Get
    $MatchedModel = $SearchModel.rows | Where-Object { $_.name.Trim().ToUpper() -eq $ModelName } | Select-Object -First 1

    if ($MatchedModel) {
        $ModelId = $MatchedModel.id
        Write-Host "[OK] Modelo encontrado! ID: $ModelId" -ForegroundColor Green
    } else {
        Write-Host "[INFO] Modelo nao existe. Buscando fabricante '$Manufacturer'..." -ForegroundColor Cyan
        $SearchMfg = Invoke-RestMethod -Uri "$ApiUrl/manufacturers?search=$([uri]::EscapeDataString($Manufacturer))" -Headers $Headers -Method Get
        $MatchedMfg = $SearchMfg.rows | Where-Object { $_.name.Trim().ToUpper() -eq $Manufacturer } | Select-Object -First 1

        if ($MatchedMfg) {
            $MfgId = $MatchedMfg.id
        } else {
            $NewMfg = Invoke-RestMethod -Uri "$ApiUrl/manufacturers" -Headers $Headers -Method Post -Body (@{ name = $Manufacturer } | ConvertTo-Json)
            if ($NewMfg.status -eq "error") { throw "API recusou criar fabricante: $($NewMfg.messages | ConvertTo-Json -Compress)" }
            $MfgId = $NewMfg.payload.id
        }

        $NewModelBody = @{
            name            = $ModelName
            category_id     = $DefaultCategoryId
            manufacturer_id = $MfgId
        } | ConvertTo-Json

        $NewModel = Invoke-RestMethod -Uri "$ApiUrl/models" -Headers $Headers -Method Post -Body $NewModelBody
        if ($NewModel.status -eq "error") { throw "API recusou criar modelo: $($NewModel.messages | ConvertTo-Json -Compress)" }
        $ModelId = $NewModel.payload.id
        Write-Host "[OK] Modelo criado! ID: $ModelId" -ForegroundColor Green
    }

    # 4. Criação ou Atualização do Ativo
    Write-Host "`n[4/5] Verificando ativo pelo Serial '$Serial'..." -ForegroundColor Yellow
    $Payload = @{
        name      = $Hostname
        serial    = $Serial
        model_id  = $ModelId
        status_id = $DefaultStatusId
    }
    if ($CompanyId) { $Payload["company_id"] = $CompanyId }

    $AssetCheck = Invoke-RestMethod -Uri "$ApiUrl/hardware/byserial/$([uri]::EscapeDataString($Serial))" -Headers $Headers -Method Get
    $AssetId = $null
    $CurrentAssignedUserId = $null

    if ($AssetCheck.total -gt 0) {
        $ExistingAsset = $AssetCheck.rows[0]
        $AssetId = $ExistingAsset.id
        if ($ExistingAsset.assigned_to) { $CurrentAssignedUserId = $ExistingAsset.assigned_to.id }

        Write-Host "[INFO] Ativo ja existe (ID: $AssetId | Tag: $($ExistingAsset.asset_tag)). Atualizando Hostname e Empresa..." -ForegroundColor Cyan
        $Payload.Remove("status_id")
        $JsonBody = $Payload | ConvertTo-Json
        $UpdateRes = Invoke-RestMethod -Uri "$ApiUrl/hardware/$AssetId" -Headers $Headers -Method Patch -Body $JsonBody
        if ($UpdateRes.status -eq "error") { throw "API recusou atualizar ativo: $($UpdateRes.messages | ConvertTo-Json -Compress)" }
        Write-Host "[OK] Ativo atualizado com sucesso!" -ForegroundColor Green
    } else {
        $UniqueTag = Get-UniqueAssetTag -BaseTag $Serial
        $Payload["asset_tag"] = $UniqueTag

        Write-Host "[INFO] Ativo novo. Cadastrando no Snipe-IT (Tag: $UniqueTag)..." -ForegroundColor Cyan
        $JsonBody = $Payload | ConvertTo-Json
        $CreateRes = Invoke-RestMethod -Uri "$ApiUrl/hardware" -Headers $Headers -Method Post -Body $JsonBody
        if ($CreateRes.status -eq "error") { throw "API recusou criar ativo: $($CreateRes.messages | ConvertTo-Json -Compress)" }
        $AssetId = $CreateRes.payload.id
        Write-Host "[OK] Ativo criado com sucesso! ID: $AssetId" -ForegroundColor Green
    }

    # 5. Busca e Vinculação de Usuário (Checkout)
    Write-Host "`n[5/5] Verificando usuario no Snipe-IT para Checkout..." -ForegroundColor Yellow
    $SnipeUserId = $null
    $Queries = @($UserEmail, $SamAccount, $FullName) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

    foreach ($Query in $Queries) {
        Write-Host "  -> Buscando usuario por: '$Query'..."
        $UserRes = Invoke-RestMethod -Uri "$ApiUrl/users?search=$([uri]::EscapeDataString($Query))" -Headers $Headers -Method Get
        if ($UserRes.total -gt 0) {
            $ExactMatch = $UserRes.rows | Where-Object {
                ($UserEmail -and $_.email -and $_.email.Trim().ToUpper() -eq $UserEmail.ToUpper()) -or
                ($SamAccount -and $_.username -and $_.username.Trim().ToUpper() -eq $SamAccount.ToUpper()) -or
                ($FullName -and $_.name -and $_.name.Trim().ToUpper() -eq $FullName)
            } | Select-Object -First 1

            if ($ExactMatch) {
                $SnipeUserId = $ExactMatch.id
                Write-Host "[OK] Usuario localizado no Snipe-IT: $($ExactMatch.name) (ID: $SnipeUserId)" -ForegroundColor Green
                break
            }
        }
    }

    if (-not $SnipeUserId) {
        Write-Host "[AVISO] Nenhum usuario correspondente encontrado no Snipe-IT. Ativo ficou sem checkout." -ForegroundColor DarkYellow
    } elseif ($CurrentAssignedUserId -eq $SnipeUserId) {
        Write-Host "[OK] O ativo ja esta atribuido a este usuario (ID: $SnipeUserId)." -ForegroundColor Green
    } else {
        if ($CurrentAssignedUserId) {
            Write-Host "[INFO] Ativo estava com outro usuario (ID: $CurrentAssignedUserId). Realizando Check-in..." -ForegroundColor Cyan
            $CheckinBody = @{ note = "DEVOLUCAO AUTOMATICA VIA AGENTE" } | ConvertTo-Json
            Invoke-RestMethod -Uri "$ApiUrl/hardware/$AssetId/checkin" -Headers $Headers -Method Post -Body $CheckinBody | Out-Null
        }

        Write-Host "[INFO] Realizando Checkout para o usuario ID $SnipeUserId..." -ForegroundColor Cyan
        $CheckoutBody = @{
            checkout_to_type = "user"
            assigned_user    = $SnipeUserId
            note             = "ATRIBUIDO AUTOMATICAMENTE PELO AGENTE ($Hostname)"
        } | ConvertTo-Json

        $CheckoutRes = Invoke-RestMethod -Uri "$ApiUrl/hardware/$AssetId/checkout" -Headers $Headers -Method Post -Body $CheckoutBody
        if ($CheckoutRes.status -eq "error") { throw "API recusou checkout: $($CheckoutRes.messages | ConvertTo-Json -Compress)" }
        Write-Host "[OK] Checkout concluido com sucesso!" -ForegroundColor Green
    }

    Write-Host "`n=== SINCRONIZACAO FINALIZADA SEM ERROS! ===" -ForegroundColor Cyan

} catch {
    Write-Host "`n================ FALHA DETECTADA ================" -ForegroundColor Red
    Write-Host "Mensagem: $($_.Exception.Message)" -ForegroundColor Red

    if ($_.Exception.Response) {
        $StatusCode = [int]$_.Exception.Response.StatusCode
        Write-Host "HTTP Status: $StatusCode" -ForegroundColor Red
        try {
            $Reader = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream())
            $ResponseBody = $Reader.ReadToEnd()
            Write-Host "Detalhe da API Snipe-IT: $ResponseBody" -ForegroundColor Yellow
        } catch {}
    }
    Write-Host "=================================================" -ForegroundColor Red
}
