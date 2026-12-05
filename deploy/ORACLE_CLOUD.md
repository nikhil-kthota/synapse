# Hosting Synapse on Oracle Cloud (Always Free)

Everything (UI, API, PostgreSQL and the Ollama model) runs on one free ARM VM, served over HTTPS at
`https://<your-ip-with-dashes>.sslip.io/synapse/`. No domain is needed and there is no running cost.

| What | Free allowance used |
|---|---|
| VM | Ampere A1 Flex, 4 OCPU, 24 GB RAM (the whole Always-Free ARM quota) |
| Disk | 100 GB boot volume (Always Free includes 200 GB) |
| HTTPS | Let's Encrypt via Caddy, hostname from sslip.io |

> **AI speed:** the VM has no GPU, so the model runs on CPU. The default is `qwen2.5-coder:3b`; a Quick
> analysis takes a few minutes. You can switch to `qwen2.5-coder:7b` (it fits in RAM but is about 2x slower).

## 1. Create the account (you do this)

Sign up at <https://signup.cloud.oracle.com>. A card is needed for identity checks, but Always-Free
resources are never charged. Pick a home region close to you: the free ARM capacity is tied to it.

## 2. Create the VM

Console → **Compute → Instances → Create instance**:

1. **Image:** Canonical Ubuntu 24.04 (or 22.04).
2. **Shape:** *Change shape* → **Ampere** → `VM.Standard.A1.Flex`, **4 OCPU, 24 GB** memory.
3. **Networking:** keep the default new VCN with a public subnet, and *Assign a public IPv4 address*.
4. **SSH keys:** *Generate a key pair* and download the private key (or paste your own public key).
5. **Boot volume:** set the size to **100 GB**.
6. Create the instance. If it reports *Out of capacity*, try another availability domain or retry later.

## 3. Open ports 80 and 443 in the cloud firewall

Instance page → the **subnet** link → its **Default Security List** → **Add Ingress Rules**:

| Source CIDR | IP protocol | Destination port |
|---|---|---|
| `0.0.0.0/0` | TCP | `80` |
| `0.0.0.0/0` | TCP | `443` |

(The VM's own firewall is opened by the setup script.)

## 4. Install and start Synapse

From your laptop (use the public IP shown on the instance page):

```bash
ssh -i path/to/private.key ubuntu@<PUBLIC_IP>
```

On the VM:

```bash
git clone https://github.com/nikhil-kthota/synapse.git
cd synapse
bash deploy/setup-vm.sh
```

The script installs Docker, opens ports 80/443, writes `.env.prod` with fresh secrets and builds the
stack. The first build takes 10-20 minutes and the model download (~2 GB) continues in the background.
It prints your URL at the end, e.g. `https://129-146-12-34.sslip.io/synapse/`.

Options (set before the first run): `OLLAMA_MODEL=qwen2.5-coder:7b bash deploy/setup-vm.sh`, or
`DOMAIN=synapse.example.com bash deploy/setup-vm.sh` if you own a domain pointed at the VM.

## Day-to-day

```bash
cd ~/synapse
docker compose -f docker-compose.prod.yml --env-file .env.prod ps            # status
docker compose -f docker-compose.prod.yml --env-file .env.prod logs -f backend
git pull && bash deploy/setup-vm.sh                                         # deploy updates
```

Data (users, graphs, docs, the model) lives in Docker volumes and survives restarts and redeploys.

## Troubleshooting

- **Site doesn't load / certificate errors:** check both ingress rules from step 3, then
  `docker compose -f docker-compose.prod.yml --env-file .env.prod logs web`. Let's Encrypt needs port 80 reachable.
- **"Static docs only" on analyses:** the model is still downloading; see `logs ollama-pull`.
- **Switching models later:** edit `OLLAMA_MODEL` in `.env.prod`, then re-run `bash deploy/setup-vm.sh`.
