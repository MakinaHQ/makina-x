# Deploy MakinaX

This README outlines the steps to deploy the MakinaX contracts and to create MakinaX module instances.

## Environment setup

- Copy `.env.example` to `.env` and fill in the required RPC URLs and the Etherscan API key.
- Build the project as described in the [root README](../README.md). `yarn build:ir` is required, as `DeployMakinaX` deploys `WeirollVM` from the IR build output.
- Some networks are preconfigured in `foundry.toml` and only require the corresponding environment variables. More networks can be added following similar configuration.
- Some chains are not supported by Etherscan and need a different verifier. For those, pass `--verifier <verifier>` to the commands below, plus `--verifier-url <api-url>` and `--etherscan-api-key <key>` if the verifier requires them, as forge does not read the verifier from `foundry.toml`.
- Notation used in the commands:
  - `<wallet-options>` - the flags specifying the deployer wallet, e.g. `--account <keystore-name>` for a Foundry keystore. For other options, refer to the [Foundry docs](https://getfoundry.sh/forge/reference/script/)
  - `<network-alias>` - must match a network name declared in `foundry.toml`
- Each script documents its env vars in its NatSpec header.

## Infrastructure Deployment

Set the `INFRA_INPUT_FILENAME` and `INFRA_OUTPUT_FILENAME` values in your `.env` file to define the input and output JSON filenames, respectively. For example, for a deployment on Ethereum Mainnet, both of these files can be named `Mainnet.json`.

1. Copy `script/deploy/inputs/infra/TEMPLATE.json` to `script/deploy/inputs/infra/{INFRA_INPUT_FILENAME}` and fill in the required variables.

   The `superAdminRoleGrant` entry sets the account granted the `ADMIN_ROLE` in the deployed `AccessManager`, with its execution delay. The `otherRoleGrants` array declares additional role grants, one entry per `roleId`/`account`/`executionDelay` triple.

   The `bridgesTargets` array declares the bridge encoders to deploy, one entry per bridge. Each entry sets a `bridgeId` and the fields required by that bridge:
   - `1` (Across V4) - requires `acrossV4SpokePool`
   - `2` (LayerZero V2) - no additional field
   - `3` (CCTP V2) - requires `cctpV2TokenMessenger`

2. Run the following command to initiate the deployment of infrastructure contracts, as well as registry and Access Management setup. This will generate an output file at `script/deploy/outputs/infra/{INFRA_OUTPUT_FILENAME}` containing the deployed contract addresses.

```shell
forge script script/deploy/DeployMakinaX.s.sol --rpc-url <network-alias> <wallet-options> --slow --broadcast --verify -vvvv
```

Note: This script performs deterministic deployment based on the deployer wallet address via the [CreateX Factory contract](https://github.com/pcaversaccio/createx). Implementation contracts already deployed by the same wallet are reused, and the script fails before broadcasting when a deterministic address is already occupied.

3. Run the following command to configure the bridge encoders deployed at step 2. The script detects the connected chain via its chain id (which must be one of the supported chains listed in the script) and registers the CCTP V2 domains and LayerZero V2 endpoint ids of the other supported chains. This script needs to be run from an address holding the `INFRA_CONFIG_ROLE` in the `AccessManager` deployed at step 2.

   The script skips the registrations already onchain with the expected value, so it can be rerun on an already configured chain. To add a chain, add it to the script's chain table and rerun the script on every other chain: only the new chain's registrations are executed (or logged in view mode).

```shell
forge script script/deploy/SetupBridgeEncoders.s.sol --rpc-url <network-alias> <wallet-options> --slow --broadcast -vvvv
```

A deployment is either staging, where the deployer keeps sole control of the `AccessManager`, or production, where control is handed to the configured accounts at step 2. Each flavor has optional `.env` settings.

### Staging: skip the AccessManager setup (step 2)

Set `SKIP_AM_SETUP=true` to skip the `AccessManager` setup at step 2 (function roles and role grants). Every function stays restricted to the `ADMIN_ROLE`, which the deployer keeps to run step 3 and the module creation scripts directly. Leave unset (or `false`) for production.

### Production: keep infra setup access (step 2)

Set `KEEP_INFRA_SETUP_ACCESS=true` at step 2 for the deployer to be able to run step 3, and further infra setup, without delay on the newly deployed `AccessManager`, despite the production access setup: it keeps the `ADMIN_ROLE` and is granted the `INFRA_CONFIG_ROLE` and the `INFRA_UPGRADE_ROLE`, with no execution delay. Step 3 is then broadcast from the deployer wallet. The input file still holds the final role grants only, so it must not grant any role to the deployer. Not compatible with `SKIP_AM_SETUP`.

Once the setup is done, on each chain, check that the super admin holds the `ADMIN_ROLE`, then renounce the deployer's roles:

```shell
cast call <access-manager> "hasRole(uint64,address)(bool,uint32)" 0 <super-admin> --rpc-url <network-alias>
for role in 1 6 0; do cast send <access-manager> "renounceRole(uint64,address)" $role <deployer> --rpc-url <network-alias> <wallet-options>; done
```

### Production: view mode (step 3)

Otherwise, in production, step 3 is run from an account holding the `INFRA_CONFIG_ROLE`. Set `VIEW_MODE=true` to log each call's target (bridge encoder) and calldata for the account to submit, alongside its `AccessManager.schedule` wrapper for roles with an execution delay, instead of broadcasting. The target chain's `--rpc-url` is still required, as the script selects the chain via its chain id. Leave the variable unset (or `false`) to broadcast.

## Module Instances

Set the `INFRA_OUTPUT_FILENAME` (from the infrastructure deployment step, used to read the `ModuleFactory` address), `MODULE_INPUT_FILENAME` and `MODULE_OUTPUT_FILENAME` values in your `.env` file.

### Standard module instance

Deployed through `ModuleFactory.createModule`, which is a permissioned call. The broadcasting address must have the `STRATEGY_DEPLOYMENT_ROLE` in the `AccessManager`.

1. Copy `script/deploy/inputs/modules/TEMPLATE.json` to `script/deploy/inputs/modules/{MODULE_INPUT_FILENAME}` and fill in the required variables.
2. Run the following command to initiate the deployment. This will generate an output file at `script/deploy/outputs/modules/{MODULE_OUTPUT_FILENAME}` containing the deployed module address.

```shell
forge script script/deploy/CreateModule.s.sol --rpc-url <network-alias> <wallet-options> --slow --broadcast -vvvv
```

### Free module instance

Deployed through `ModuleFactory.createModuleFree`, which is callable by anyone while free deployment is enabled on the `ModuleFactory`. The service parameters (provider and swap fee rate) are enforced by the factory, so the input file omits them.

1. Copy `script/deploy/inputs/modules/Free-TEMPLATE.json` to `script/deploy/inputs/modules/{MODULE_INPUT_FILENAME}` and fill in the required variables.
2. Run the following command to initiate the deployment. This will generate an output file at `script/deploy/outputs/modules/{MODULE_OUTPUT_FILENAME}` containing the deployed module address.

```shell
forge script script/deploy/CreateModuleFree.s.sol --rpc-url <network-alias> <wallet-options> --slow --broadcast -vvvv
```

### Production: view mode

In production, a standard module instance is created from an account holding the `STRATEGY_DEPLOYMENT_ROLE`. Set `VIEW_MODE=true` to log the call's target (`ModuleFactory`) and calldata for that account to submit, alongside its `AccessManager.schedule` wrapper for roles with an execution delay, instead of broadcasting. The calldata is built from the input files only, so no `--rpc-url` or `<wallet-options>` are needed, and no output file is written (`MODULE_OUTPUT_FILENAME` can be left unset). The setting applies to both scripts above. Leave the variable unset (or `false`) to broadcast.
