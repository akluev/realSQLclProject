# VM Configuration and Upgrade Documentation

This folder contains practical instructions for configuring and upgrading Oracle database VMs used in SQLcl Project workflows.

## Contents

| Guide | Topics |
| --- | --- |
| [01. Configure APEX and ORDS on Secondary PDB](01.-Configure-APEX-and-ORDS-on-Secondary-PDB.md) | Install APEX in `FREEPDB2`, expose APEX through ORDS, and configure an additional database pool. |
| [02. Upgrade ORDS and APEX Images on a VM](02.-Upgrade-ORDS-and-APEX-Images-on-VM.md) | Upgrade standalone ORDS, switch the APEX static images directory, verify startup, and trace the VM boot launcher. |
| [03. Apply an APEX 26.2.x Patch Set on a VM](03.-Apply-APEX-26.2-Patch-Set-on-VM.md) | Step-by-step runbook for the monthly APEX 26.2 patch set (bug 40040466): `catpatch.sql`, CDN prefix, images directory, verification. |

See the [Documentation Index](../INDEX.md) for all repository guides.
