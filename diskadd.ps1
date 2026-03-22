
param(
    [string]$vCenter,
    [string]$User,
    [string]$Password,
    [string]$VMName,
    [int]$DiskSizeGB
)

# Connect to vCenter
Connect-VIServer -Server $vCenter -User $User -Password $Password

# Get VM object
$vm = Get-VM -Name $VMName
if (-not $vm) {
    Write-Host "ERROR: VM $VMName not found!" -ForegroundColor Red
    Disconnect-VIServer -Confirm:$false
    exit 1
}

# Get datastore info (first datastore of the VM)
$datastore = ($vm | Get-Datastore)[0]
$capacityGB = [math]::Round($datastore.CapacityGB, 2)
$freeSpaceGB = [math]::Round($datastore.FreeSpaceGB, 2)
$utilization = [math]::Round((($capacityGB - $freeSpaceGB) / $capacityGB) * 100, 2)

Write-Host "Datastore: $($datastore.Name)"
Write-Host "Capacity: $capacityGB GB"
Write-Host "Free Space: $freeSpaceGB GB"
Write-Host "Utilization: $utilization %"
Write-Host "Requested Disk Size: $DiskSizeGB GB"

# Check thresholds
if ($utilization -ge 90) {
    Write-Host "CRITICAL: Utilization >= 90%. Cannot add disk." -ForegroundColor Red
    Disconnect-VIServer -Confirm:$false
    exit 1
}

if ($freeSpaceGB -lt $DiskSizeGB) {
    Write-Host "INSUFFICIENT SPACE: Available $freeSpaceGB GB, Required $DiskSizeGB GB" -ForegroundColor Red
    Disconnect-VIServer -Confirm:$false
    exit 1
}

# Try adding disk
Write-Host "Adding $DiskSizeGB GB disk to VM $VMName..."
try {
    $newDisk = New-HardDisk -VM $vm -CapacityGB $DiskSizeGB -Datastore $datastore -StorageFormat Thin -ErrorAction Stop
    Write-Host "Successfully added $DiskSizeGB GB disk to VM $VMName" -ForegroundColor Green
} catch {
    Write-Host "FAILED to add disk: $($_.Exception.Message)" -ForegroundColor Red
    Disconnect-VIServer -Confirm:$false
    exit 1
}

# Disconnect from vCenter
Disconnect-VIServer -Confirm:$false

