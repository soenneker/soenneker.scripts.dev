#Requires -RunAsAdministrator

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $UserName,

    [string] $Domain
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($Domain)) {
    # Personal Microsoft accounts normally use their email address.
    $Domain = if ($UserName.Contains('@')) { 'MicrosoftAccount' } else { $env:COMPUTERNAME }
}

if (-not ('WindowsAutoLogon.LsaSecret' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace WindowsAutoLogon
{
    public static class LsaSecret
    {
        private const uint PolicyCreateSecret = 0x00000020;

        [StructLayout(LayoutKind.Sequential)]
        private struct LsaUnicodeString
        {
            public ushort Length;
            public ushort MaximumLength;
            public IntPtr Buffer;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct LsaObjectAttributes
        {
            public uint Length;
            public IntPtr RootDirectory;
            public IntPtr ObjectName;
            public uint Attributes;
            public IntPtr SecurityDescriptor;
            public IntPtr SecurityQualityOfService;
        }

        [DllImport("advapi32.dll", SetLastError = true)]
        private static extern uint LsaOpenPolicy(
            IntPtr systemName,
            ref LsaObjectAttributes objectAttributes,
            uint desiredAccess,
            out IntPtr policyHandle);

        [DllImport("advapi32.dll")]
        private static extern uint LsaStorePrivateData(
            IntPtr policyHandle,
            ref LsaUnicodeString keyName,
            ref LsaUnicodeString privateData);

        [DllImport("advapi32.dll")]
        private static extern uint LsaNtStatusToWinError(uint status);

        [DllImport("advapi32.dll")]
        private static extern uint LsaClose(IntPtr policyHandle);

        public static void Set(string key, IntPtr secretBuffer, int secretCharacterLength)
        {
            if (string.IsNullOrEmpty(key))
                throw new ArgumentException("The secret name is required.", "key");

            if (secretBuffer == IntPtr.Zero)
                throw new ArgumentException("The secret buffer is required.", "secretBuffer");

            IntPtr keyBuffer = IntPtr.Zero;
            IntPtr policyHandle = IntPtr.Zero;

            try
            {
                keyBuffer = Marshal.StringToHGlobalUni(key);

                var keyName = new LsaUnicodeString
                {
                    Buffer = keyBuffer,
                    Length = checked((ushort)(key.Length * sizeof(char))),
                    MaximumLength = checked((ushort)((key.Length + 1) * sizeof(char)))
                };

                var privateData = new LsaUnicodeString
                {
                    Buffer = secretBuffer,
                    Length = checked((ushort)(secretCharacterLength * sizeof(char))),
                    MaximumLength = checked((ushort)((secretCharacterLength + 1) * sizeof(char)))
                };

                var attributes = new LsaObjectAttributes
                {
                    Length = (uint)Marshal.SizeOf(typeof(LsaObjectAttributes))
                };

                ThrowIfFailed(LsaOpenPolicy(
                    IntPtr.Zero,
                    ref attributes,
                    PolicyCreateSecret,
                    out policyHandle));

                ThrowIfFailed(LsaStorePrivateData(policyHandle, ref keyName, ref privateData));
            }
            finally
            {
                if (policyHandle != IntPtr.Zero)
                    LsaClose(policyHandle);

                if (keyBuffer != IntPtr.Zero)
                    Marshal.FreeHGlobal(keyBuffer);
            }
        }

        private static void ThrowIfFailed(uint status)
        {
            if (status == 0)
                return;

            int error = unchecked((int)LsaNtStatusToWinError(status));
            throw new Win32Exception(error);
        }
    }
}
'@
}

$credentialName = "$Domain\$UserName"
$credential = Get-Credential `
    -UserName $credentialName `
    -Message 'Enter the account password (not the Windows Hello PIN).'

$passwordPointer = [IntPtr]::Zero

try {
    $passwordPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($credential.Password)
    [WindowsAutoLogon.LsaSecret]::Set('DefaultPassword', $passwordPointer, $credential.Password.Length)

    $winlogonPath = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'

    New-ItemProperty -Path $winlogonPath -Name 'AutoAdminLogon' -Value '1' -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $winlogonPath -Name 'DefaultUserName' -Value $UserName -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $winlogonPath -Name 'DefaultDomainName' -Value $Domain -PropertyType String -Force | Out-Null

    # Remove a plaintext password left by netplwiz or an older script, if present.
    Remove-ItemProperty -Path $winlogonPath -Name 'DefaultPassword' -ErrorAction SilentlyContinue

    Write-Host "Automatic logon enabled for $credentialName." -ForegroundColor Green
    Write-Host 'Restart Windows to test it.'
}
finally {
    if ($passwordPointer -ne [IntPtr]::Zero) {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($passwordPointer)
    }
}
