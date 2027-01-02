# Nember miner

EmberPow miner for Nember (NEMB). The instance script downloads the official nember-miner 1.2.9 Linux package, checks the release checksum, and mines to the public address in `mining-address.txt`.

Each accepted share is checked from the submitted header, nonce, and mix hash. The log then prints that share's difficulty and percent of block difficulty.

This repo does not contain a private key. Ordinary KawPow miners cannot mine Nember.

## Vast or another Linux GPU instance

Use an NVIDIA instance with driver 570 or newer, at least 30 GB disk, and SSH turned on. Leave `entrypoint.sh` alone. Paste this into the On-start script box:

```bash
curl -fsSL https://raw.githubusercontent.com/bbwin90/nember/main/vast-onstart.sh | bash
```

That starts solo mining on `pool.nember.org:6364`. The pool fee is 0%. A found block pays 25 NEMB to the address. Coins can be spent after 100 blocks.

After the instance is running, SSH in and watch the miner:

```bash
tail -f /root/nemb-miner.log
```

The On-start box has no keyboard, so the paste above starts solo. To mine a different pool, paste a `host:port` instead:

```bash
curl -fsSL https://raw.githubusercontent.com/bbwin90/nember/main/vast-onstart.sh | bash -s veinpool.fr:3541
```

Or SSH in and switch the same instance:

```bash
bash /root/nember/start-nemb.sh solo
bash /root/nember/start-nemb.sh veinpool.fr:3541
```

A pool that needs a password can use `NEMB_POOL_PASS` before the start command.

## Update an instance that is already mining

```bash
curl -fsSL https://raw.githubusercontent.com/bbwin90/nember/main/vast-onstart.sh | bash
```

## Address

The miner pays `Nef5Ut8URUajqakY2BLX9aC9hpq78MbUyv`.

Explorer: https://explorer.nember.org/address/Nef5Ut8URUajqakY2BLX9aC9hpq78MbUyv
Pool view: https://explorer.nember.org/api/pool/Nef5Ut8URUajqakY2BLX9aC9hpq78MbUyv
