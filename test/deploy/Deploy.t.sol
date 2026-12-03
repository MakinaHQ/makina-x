// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.35;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {
    AccessManagerUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/manager/AccessManagerUpgradeable.sol";

import {Errors} from "src/libraries/Errors.sol";
import {IMakinaXModule} from "src/interfaces/IMakinaXModule.sol";
import {ICctpV2BridgeEncoder} from "src/interfaces/ICctpV2BridgeEncoder.sol";
import {ILayerZeroV2BridgeEncoder} from "src/interfaces/ILayerZeroV2BridgeEncoder.sol";
import {AcrossV4BridgeEncoder} from "src/bridge-encoders/AcrossV4BridgeEncoder.sol";
import {CctpV2BridgeEncoder} from "src/bridge-encoders/CctpV2BridgeEncoder.sol";
import {LayerZeroV2BridgeEncoder} from "src/bridge-encoders/LayerZeroV2BridgeEncoder.sol";
import {MakinaXRegistry} from "src/registry/MakinaXRegistry.sol";
import {ModuleFactory} from "src/factory/ModuleFactory.sol";

import {CreateModule} from "script/deploy/CreateModule.s.sol";
import {CreateModuleFree} from "script/deploy/CreateModuleFree.s.sol";
import {DeployMakinaX} from "script/deploy/DeployMakinaX.s.sol";
import {SetupBridgeEncoders} from "script/deploy/SetupBridgeEncoders.s.sol";

import {Constants} from "../utils/Constants.sol";
import {Roles} from "../utils/Roles.sol";
import {Base} from "../base/Base.sol";

contract Deploy_Scripts_Test is Base, Constants, Test {
    DeployMakinaX public deployMakinaX;
    CreateModule public createModule;
    CreateModuleFree public createModuleFree;

    function test_LoadParamsFromEnv() public {
        string memory basePath = string.concat(vm.projectRoot(), "/script/deploy/");
        string memory filename = _testFilename();
        string memory freeFilename = _freeTestFilename();
        string memory infraOutputJson = vm.readFile(string.concat(basePath, "outputs/infra/", filename));

        vm.setEnv("INFRA_INPUT_FILENAME", filename);
        vm.setEnv("INFRA_OUTPUT_FILENAME", filename);
        vm.setEnv("SKIP_AM_SETUP", "true");
        vm.setEnv("KEEP_INFRA_SETUP_ACCESS", "true");
        deployMakinaX = new DeployMakinaX();
        deployMakinaX.loadParamsFromEnv();

        assertTrue(deployMakinaX.skipAMSetup());
        assertTrue(deployMakinaX.keepInfraSetupAccess());
        assertEq(deployMakinaX.outputPath(), string.concat(basePath, "outputs/infra/", filename));

        address superAdmin = vm.parseJsonAddress(deployMakinaX.inputJson(), ".superAdminRoleGrant.account");
        assertTrue(superAdmin != address(0));

        address feeCollector = vm.parseJsonAddress(deployMakinaX.inputJson(), ".feeCollector");
        assertTrue(feeCollector != address(0));

        address morpho = vm.parseJsonAddress(deployMakinaX.inputJson(), ".flashLoanProviders.morpho");
        assertTrue(morpho != address(0));

        assertTrue(vm.keyExistsJson(deployMakinaX.inputJson(), ".otherRoleGrants[0]"));
        assertTrue(vm.keyExistsJson(deployMakinaX.inputJson(), ".bridgesTargets[0]"));

        // The module scripts read the factory from the infra output file
        vm.setEnv("MODULE_INPUT_FILENAME", filename);
        vm.setEnv("MODULE_OUTPUT_FILENAME", filename);
        vm.setEnv("VIEW_MODE", "false");
        createModule = new CreateModule();
        createModule.loadParamsFromEnv();

        assertFalse(createModule.viewMode());
        assertEq(address(createModule.moduleFactory()), vm.parseJsonAddress(infraOutputJson, ".ModuleFactory"));
        assertEq(createModule.moduleOutputPath(), string.concat(basePath, "outputs/modules/", filename));

        address moduleSafe = vm.parseJsonAddress(createModule.moduleInputJson(), ".safe");
        assertTrue(moduleSafe != address(0));

        bytes32 moduleSalt = vm.parseJsonBytes32(createModule.moduleInputJson(), ".salt");
        assertTrue(moduleSalt != bytes32(0));

        assertTrue(vm.keyExistsJson(createModule.moduleInputJson(), ".initialProvider"));

        vm.setEnv("MODULE_INPUT_FILENAME", freeFilename);
        vm.setEnv("MODULE_OUTPUT_FILENAME", freeFilename);
        createModuleFree = new CreateModuleFree();
        createModuleFree.loadParamsFromEnv();

        assertEq(address(createModuleFree.moduleFactory()), vm.parseJsonAddress(infraOutputJson, ".ModuleFactory"));
        assertEq(createModuleFree.moduleOutputPath(), string.concat(basePath, "outputs/modules/", freeFilename));

        address freeModuleSafe = vm.parseJsonAddress(createModuleFree.moduleInputJson(), ".safe");
        assertTrue(freeModuleSafe != address(0));

        bytes32 freeModuleSalt = vm.parseJsonBytes32(createModuleFree.moduleInputJson(), ".salt");
        assertTrue(freeModuleSalt != bytes32(0));

        // The bridge encoders setup script reads the AccessManager and the encoders from the infra output file
        vm.setEnv("VIEW_MODE", "true");
        SetupBridgeEncoders setupBridgeEncoders = new SetupBridgeEncoders();
        setupBridgeEncoders.loadParamsFromEnv();

        assertTrue(setupBridgeEncoders.viewMode());
        assertEq(setupBridgeEncoders.accessManager(), vm.parseJsonAddress(infraOutputJson, ".AccessManager"));
        assertEq(
            setupBridgeEncoders.bridgeEncoders(CCTP_V2_BRIDGE_ID),
            vm.parseJsonAddress(infraOutputJson, string.concat(".BridgeEncoders.", vm.toString(CCTP_V2_BRIDGE_ID)))
        );
        assertEq(
            setupBridgeEncoders.bridgeEncoders(LAYER_ZERO_V2_BRIDGE_ID),
            vm.parseJsonAddress(
                infraOutputJson, string.concat(".BridgeEncoders.", vm.toString(LAYER_ZERO_V2_BRIDGE_ID))
            )
        );
    }

    function testScript_DeployMakinaX() public {
        vm.createSelectFork({urlOrAlias: getChain(ETHEREUM_CHAIN_ID).chainAlias});

        deployMakinaX = new DeployMakinaX();
        deployMakinaX.setFilenames(_testFilename(), "");
        deployMakinaX.run();

        (MakinaXInfra memory infra, uint16[] memory bridgeIds, address[] memory bridgeEncoders) =
            deployMakinaX.deployment();

        // Check that the deployment matches the committed record
        assertEq(vm.parseJsonAddress(_record("infra", _testFilename()), ".ModuleFactory"), address(infra.moduleFactory));

        string memory inputJson = deployMakinaX.inputJson();

        address accessManager = address(infra.accessManager);
        address expectedFeeCollector = vm.parseJsonAddress(inputJson, ".feeCollector");
        address expectedMorpho = vm.parseJsonAddress(inputJson, ".flashLoanProviders.morpho");

        // Check that a new AccessManager is deployed
        assertTrue(accessManager != address(0));

        // Check that a new WeirollVM is deployed
        assertTrue(IMakinaXModule(infra.makinaXModuleImplem).weirollVm().code.length > 0);

        // Check that MakinaXRegistry is correctly set up
        assertEq(infra.registry.moduleFactory(), address(infra.moduleFactory));
        assertEq(infra.registry.moduleImplementation(), infra.makinaXModuleImplem);
        assertEq(infra.registry.feeCollector(), expectedFeeCollector);
        assertEq(infra.registry.flashLoanModule(), address(infra.flashLoanModule));

        // Check that MakinaXRegistry and ModuleFactory are authed by the deployed access manager
        assertEq(infra.registry.authority(), accessManager);
        assertEq(infra.moduleFactory.authority(), accessManager);

        // Check that ModuleFactory is correctly set up
        assertEq(infra.moduleFactory.defaultProvider(), vm.parseJsonAddress(inputJson, ".defaultProvider"));
        assertEq(infra.moduleFactory.defaultSwapFeeRate(), vm.parseJsonUint(inputJson, ".defaultSwapFeeRate"));
        assertEq(infra.moduleFactory.freeDeployment(), vm.parseJsonBool(inputJson, ".freeDeployment"));

        // Check that FlashLoanModule is correctly wired up
        assertEq(infra.flashLoanModule.moduleFactory(), address(infra.moduleFactory));
        assertEq(infra.flashLoanModule.morpho(), expectedMorpho);

        // Check that MakinaXModule implementation is correctly wired up
        assertEq(IMakinaXModule(infra.makinaXModuleImplem).registry(), address(infra.registry));

        // Check that bridge encoders are correctly set up and registered
        assertEq(bridgeIds.length, bridgeEncoders.length);
        uint256 expectedBridgesLen = _bridgesTargetsLength(inputJson);
        assertEq(bridgeIds.length, expectedBridgesLen);

        for (uint256 i; i < expectedBridgesLen; ++i) {
            string memory base = string.concat(".bridgesTargets[", vm.toString(i), "]");
            uint16 expectedBridgeId = uint16(vm.parseJsonUint(inputJson, string.concat(base, ".bridgeId")));

            assertEq(bridgeIds[i], expectedBridgeId);
            assertEq(infra.registry.getBridgeEncoder(expectedBridgeId), bridgeEncoders[i]);

            if (expectedBridgeId == ACROSS_V4_BRIDGE_ID) {
                address expectedSpokePool = vm.parseJsonAddress(inputJson, string.concat(base, ".acrossV4SpokePool"));
                assertEq(AcrossV4BridgeEncoder(bridgeEncoders[i]).acrossV4SpokePool(), expectedSpokePool);
                assertEq(AcrossV4BridgeEncoder(bridgeEncoders[i]).authority(), accessManager);
            } else if (expectedBridgeId == LAYER_ZERO_V2_BRIDGE_ID) {
                assertEq(LayerZeroV2BridgeEncoder(bridgeEncoders[i]).authority(), accessManager);
            } else if (expectedBridgeId == CCTP_V2_BRIDGE_ID) {
                address expectedMessenger = vm.parseJsonAddress(inputJson, string.concat(base, ".cctpV2TokenMessenger"));
                assertEq(CctpV2BridgeEncoder(bridgeEncoders[i]).cctpV2TokenMessenger(), expectedMessenger);
                assertEq(CctpV2BridgeEncoder(bridgeEncoders[i]).authority(), accessManager);
            } else {
                revert("unsupported bridgeId");
            }
        }

        _assertAMFunctionRoles(infra.accessManager, infra, bridgeIds, bridgeEncoders, true);
        _assertRoleGuardians(infra.accessManager);
        _assertAMRoleGrants(infra.accessManager, inputJson);

        // The deployer no longer holds ADMIN_ROLE
        (bool isMember,) = infra.accessManager.hasRole(infra.accessManager.ADMIN_ROLE(), deployMakinaX.deployer());
        assertFalse(isMember);

        // The AccessManager's own proxy admin is owned by the AccessManager itself
        assertEq(Ownable(getProxyAdmin(accessManager)).owner(), accessManager);
    }

    function testScript_DeployMakinaX_SkipAMSetup() public {
        vm.createSelectFork({urlOrAlias: getChain(ETHEREUM_CHAIN_ID).chainAlias});

        deployMakinaX = new DeployMakinaX();
        deployMakinaX.setFilenames(_testFilename(), "");
        deployMakinaX.setSkipAMSetup(true);
        deployMakinaX.run();

        (MakinaXInfra memory infra, uint16[] memory bridgeIds, address[] memory bridgeEncoders) =
            deployMakinaX.deployment();
        address accessManager = address(infra.accessManager);

        // Every function stays restricted to ADMIN_ROLE, which the deployer keeps as sole holder
        _assertAMFunctionRoles(infra.accessManager, infra, bridgeIds, bridgeEncoders, false);
        uint64 adminRole = infra.accessManager.ADMIN_ROLE();
        (bool isMember,) = infra.accessManager.hasRole(adminRole, deployMakinaX.deployer());
        assertTrue(isMember);
        (isMember,) = infra.accessManager
            .hasRole(adminRole, vm.parseJsonAddress(deployMakinaX.inputJson(), ".superAdminRoleGrant.account"));
        assertFalse(isMember);

        // The AccessManager's own proxy admin is owned by the AccessManager itself
        assertEq(Ownable(getProxyAdmin(accessManager)).owner(), accessManager);
    }

    function testScript_DeployMakinaX_KeepInfraSetupAccess() public {
        vm.createSelectFork({urlOrAlias: getChain(ETHEREUM_CHAIN_ID).chainAlias});

        deployMakinaX = new DeployMakinaX();
        deployMakinaX.setFilenames(_testFilename(), "");
        deployMakinaX.setKeepInfraSetupAccess(true);
        deployMakinaX.run();

        (MakinaXInfra memory infra, uint16[] memory bridgeIds, address[] memory bridgeEncoders) =
            deployMakinaX.deployment();

        // The AccessManager setup runs as in production
        _assertAMFunctionRoles(infra.accessManager, infra, bridgeIds, bridgeEncoders, true);
        _assertRoleGuardians(infra.accessManager);
        _assertAMRoleGrants(infra.accessManager, deployMakinaX.inputJson());

        // The deployer keeps its infra setup access
        _assertKeepsInfraSetupAccess(infra.accessManager, deployMakinaX.deployer());

        // So it runs the bridge encoders setup directly, without governance
        SetupBridgeEncoders setupBridgeEncoders = new SetupBridgeEncoders();
        setupBridgeEncoders.setParams(address(infra.accessManager), bridgeIds, bridgeEncoders);
        setupBridgeEncoders.run();

        assertEq(ICctpV2BridgeEncoder(infra.registry.getBridgeEncoder(CCTP_V2_BRIDGE_ID)).getCctpDomain(42161), 3);
        assertEq(
            ILayerZeroV2BridgeEncoder(infra.registry.getBridgeEncoder(LAYER_ZERO_V2_BRIDGE_ID)).getLzEndpointId(42161),
            30110
        );
    }

    function testScript_DeployMakinaX_RevertWhen_SkipAMSetupAndKeepInfraSetupAccess() public {
        deployMakinaX = new DeployMakinaX();
        deployMakinaX.setFilenames(_testFilename(), "");
        deployMakinaX.setSkipAMSetup(true);
        deployMakinaX.setKeepInfraSetupAccess(true);

        // Skipping the AccessManager setup already leaves the deployer as sole admin
        vm.expectRevert(bytes("DeployMakinaX: SKIP_AM_SETUP and KEEP_INFRA_SETUP_ACCESS both set"));
        deployMakinaX.run();
    }

    /// forge-config: default.allow_internal_expect_revert = true
    function test_SetupAccessManagerRoles_RevertWhen_KeepInfraSetupAccessAndDeployerIsSuperAdmin() public {
        address admin = address(this);
        AccessManagerUpgradeable accessManager = _deployAccessManager(admin, admin);

        // The deployer renounces its access once the setup is done, so it cannot be a final role holder
        AMRoleGrant memory superAdminRoleGrant = AMRoleGrant({roleId: 0, account: admin, executionDelay: 0});

        vm.expectRevert(bytes("Base: deployer in role grants"));
        setupAccessManagerRoles(accessManager, superAdminRoleGrant, new AMRoleGrant[](0), admin, true);
    }

    /// forge-config: default.allow_internal_expect_revert = true
    function test_SetupAccessManagerRoles_RevertWhen_KeepInfraSetupAccessAndRoleGrantedToDeployer() public {
        address admin = address(this);
        AccessManagerUpgradeable accessManager = _deployAccessManager(admin, admin);

        AMRoleGrant memory superAdminRoleGrant =
            AMRoleGrant({roleId: 0, account: makeAddr("MakinaDAO"), executionDelay: 0});
        AMRoleGrant[] memory otherRoleGrants = new AMRoleGrant[](1);
        // A delayed grant would clash with the deployer's undelayed infra setup access
        otherRoleGrants[0] = AMRoleGrant({roleId: Roles.INFRA_CONFIG_ROLE, account: admin, executionDelay: 1 days});

        vm.expectRevert(bytes("Base: deployer in role grants"));
        setupAccessManagerRoles(accessManager, superAdminRoleGrant, otherRoleGrants, admin, true);
    }

    function test_SetupAccessManagerRoles_KeepsAdminRoleWhenDeployerIsSuperAdmin() public {
        address admin = address(this);
        AccessManagerUpgradeable accessManager = _deployAccessManager(admin, admin);

        AMRoleGrant memory superAdminRoleGrant = AMRoleGrant({roleId: 0, account: admin, executionDelay: 0});
        setupAccessManagerRoles(accessManager, superAdminRoleGrant, new AMRoleGrant[](0), admin, false);

        (bool isMember,) = accessManager.hasRole(accessManager.ADMIN_ROLE(), admin);
        assertTrue(isMember);
    }

    /// forge-config: default.allow_internal_expect_revert = true
    function test_SetupAccessManagerRoles_RevertWhen_ZeroRoleGrantAccount() public {
        address admin = address(this);
        AccessManagerUpgradeable accessManager = _deployAccessManager(admin, admin);

        AMRoleGrant memory superAdminRoleGrant =
            AMRoleGrant({roleId: 0, account: makeAddr("MakinaDAO"), executionDelay: 0});
        AMRoleGrant[] memory otherRoleGrants = new AMRoleGrant[](1);
        otherRoleGrants[0] = AMRoleGrant({roleId: Roles.INFRA_CONFIG_ROLE, account: address(0), executionDelay: 0});

        vm.expectRevert(bytes("zero roleGrant account address"));
        setupAccessManagerRoles(accessManager, superAdminRoleGrant, otherRoleGrants, admin, false);
    }

    function testScript_CreateModule() public {
        vm.createSelectFork({urlOrAlias: getChain(ETHEREUM_CHAIN_ID).chainAlias});

        deployMakinaX = new DeployMakinaX();
        deployMakinaX.setFilenames(_testFilename(), "");
        deployMakinaX.setSkipAMSetup(true);
        deployMakinaX.run();

        (MakinaXInfra memory infra,,) = deployMakinaX.deployment();

        createModule = new CreateModule();
        createModule.setParams(address(infra.moduleFactory), _testFilename(), "");
        createModule.run();

        string memory inputJson = createModule.moduleInputJson();
        IMakinaXModule module = IMakinaXModule(createModule.deployment());

        // Check that the deployment matches the committed record
        assertEq(vm.parseJsonAddress(_record("modules", _testFilename()), ".MakinaXModule"), address(module));

        // The module is a clone of the registered implementation, at the address derived from the input salt
        bytes32 salt = vm.parseJsonBytes32(inputJson, ".salt");
        assertEq(
            address(module),
            Clones.predictDeterministicAddress(infra.makinaXModuleImplem, salt, address(infra.moduleFactory))
        );

        _assertModuleSetup(module, infra, inputJson);

        // Service params are taken from the input file
        assertEq(module.provider(), vm.parseJsonAddress(inputJson, ".initialProvider"));
        assertEq(module.swapFeeRate(), vm.parseJsonUint(inputJson, ".initialSwapFeeRate"));
    }

    function testScript_CreateModuleFree() public {
        vm.createSelectFork({urlOrAlias: getChain(ETHEREUM_CHAIN_ID).chainAlias});

        deployMakinaX = new DeployMakinaX();
        deployMakinaX.setFilenames(_testFilename(), "");
        deployMakinaX.setSkipAMSetup(true);
        deployMakinaX.run();

        (MakinaXInfra memory infra,,) = deployMakinaX.deployment();

        createModuleFree = new CreateModuleFree();
        createModuleFree.setParams(address(infra.moduleFactory), _freeTestFilename(), "");
        createModuleFree.run();

        string memory inputJson = createModuleFree.moduleInputJson();
        IMakinaXModule module = IMakinaXModule(createModuleFree.deployment());

        // Check that the deployment matches the committed record
        assertEq(vm.parseJsonAddress(_record("modules", _freeTestFilename()), ".MakinaXModule"), address(module));

        // The salt is namespaced by the broadcasting account, which is the same default sender as the infra deployer
        bytes32 salt = vm.parseJsonBytes32(inputJson, ".salt");
        bytes32 namespacedSalt = keccak256(abi.encode(deployMakinaX.deployer(), salt));
        assertEq(
            address(module),
            Clones.predictDeterministicAddress(infra.makinaXModuleImplem, namespacedSalt, address(infra.moduleFactory))
        );

        _assertModuleSetup(module, infra, inputJson);

        // Service params are enforced by the factory
        assertEq(module.provider(), infra.moduleFactory.defaultProvider());
        assertEq(module.swapFeeRate(), infra.moduleFactory.defaultSwapFeeRate());
    }

    function testScript_SetupBridgeEncoders() public {
        vm.createSelectFork({urlOrAlias: getChain(ETHEREUM_CHAIN_ID).chainAlias});

        deployMakinaX = new DeployMakinaX();
        deployMakinaX.setFilenames(_testFilename(), "");
        deployMakinaX.setSkipAMSetup(true);
        deployMakinaX.run();

        (MakinaXInfra memory infra, uint16[] memory bridgeIds, address[] memory bridgeEncoders) =
            deployMakinaX.deployment();

        SetupBridgeEncoders setupBridgeEncoders = new SetupBridgeEncoders();
        setupBridgeEncoders.setParams(address(infra.accessManager), bridgeIds, bridgeEncoders);
        setupBridgeEncoders.run();

        address cctpEncoder;
        address lzEncoder;
        for (uint256 i; i < bridgeIds.length; ++i) {
            if (bridgeIds[i] == CCTP_V2_BRIDGE_ID) {
                cctpEncoder = bridgeEncoders[i];
            } else if (bridgeIds[i] == LAYER_ZERO_V2_BRIDGE_ID) {
                lzEncoder = bridgeEncoders[i];
            }
        }

        // CCTP domains of foreign chains are registered (Ethereum's own domain 0 is auto-registered)
        assertEq(ICctpV2BridgeEncoder(cctpEncoder).getCctpDomain(1), 0);
        assertEq(ICctpV2BridgeEncoder(cctpEncoder).getCctpDomain(42161), 3);
        assertEq(ICctpV2BridgeEncoder(cctpEncoder).getCctpDomain(8453), 6);

        // Chains without CCTP support are not registered
        vm.expectRevert(Errors.CctpDomainNotRegistered.selector);
        ICctpV2BridgeEncoder(cctpEncoder).getCctpDomain(4663);

        // LayerZero endpoint ids of foreign chains are registered
        assertEq(ILayerZeroV2BridgeEncoder(lzEncoder).getLzEndpointId(42161), 30110);
        assertEq(ILayerZeroV2BridgeEncoder(lzEncoder).getLzEndpointId(4663), 30416);

        // Rerunning on an already configured chain registers nothing
        vm.recordLogs();
        setupBridgeEncoders.run();
        assertEq(vm.getRecordedLogs().length, 0);

        // A registration whose onchain value differs from the table is corrected, and nothing else is touched
        vm.prank(deployMakinaX.deployer());
        ICctpV2BridgeEncoder(cctpEncoder).setCctpDomain(42161, 99);

        vm.recordLogs();
        setupBridgeEncoders.run();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1);
        assertEq(logs[0].emitter, cctpEncoder);
        assertEq(logs[0].topics[0], ICctpV2BridgeEncoder.CctpDomainRegistered.selector);
        assertEq(ICctpV2BridgeEncoder(cctpEncoder).getCctpDomain(42161), 3);
    }

    function testScript_CreateModule_ViewMode() public {
        vm.createSelectFork({urlOrAlias: getChain(ETHEREUM_CHAIN_ID).chainAlias});

        deployMakinaX = new DeployMakinaX();
        deployMakinaX.setFilenames(_testFilename(), "");
        deployMakinaX.setSkipAMSetup(true);
        deployMakinaX.run();

        (MakinaXInfra memory infra,,) = deployMakinaX.deployment();

        // View mode: the calldata is logged, the factory is never called and nothing is deployed
        createModule = new CreateModule();
        createModule.setParams(address(infra.moduleFactory), _testFilename(), "");
        createModule.setViewMode(true);

        vm.expectCall(address(infra.moduleFactory), abi.encodeWithSelector(ModuleFactory.createModule.selector), 0);
        createModule.run();

        assertEq(createModule.deployment(), address(0));
    }

    function testScript_SetupBridgeEncoders_ViewMode() public {
        vm.createSelectFork({urlOrAlias: getChain(ETHEREUM_CHAIN_ID).chainAlias});

        deployMakinaX = new DeployMakinaX();
        deployMakinaX.setFilenames(_testFilename(), "");
        deployMakinaX.setSkipAMSetup(true);
        deployMakinaX.run();

        (MakinaXInfra memory infra, uint16[] memory bridgeIds, address[] memory bridgeEncoders) =
            deployMakinaX.deployment();

        // View mode: the calls are built and logged, nothing is sent
        SetupBridgeEncoders setupBridgeEncoders = new SetupBridgeEncoders();
        setupBridgeEncoders.setParams(address(infra.accessManager), bridgeIds, bridgeEncoders);
        setupBridgeEncoders.setViewMode(true);

        for (uint256 i; i < bridgeIds.length; ++i) {
            if (bridgeIds[i] == CCTP_V2_BRIDGE_ID) {
                vm.expectCall(bridgeEncoders[i], abi.encodeWithSelector(ICctpV2BridgeEncoder.setCctpDomain.selector), 0);
            } else if (bridgeIds[i] == LAYER_ZERO_V2_BRIDGE_ID) {
                vm.expectCall(
                    bridgeEncoders[i], abi.encodeWithSelector(ILayerZeroV2BridgeEncoder.setLzEndpointId.selector), 0
                );
            }
        }
        setupBridgeEncoders.run();
    }

    function _assertModuleSetup(IMakinaXModule module, MakinaXInfra memory infra, string memory inputJson)
        internal
        view
    {
        assertTrue(infra.moduleFactory.isMakinaXModule(address(module)));

        assertEq(module.registry(), address(infra.registry));

        assertEq(module.safe(), vm.parseJsonAddress(inputJson, ".safe"));
        assertEq(uint256(module.operatingMode()), vm.parseJsonUint(inputJson, ".initialOperatingMode"));
        assertEq(module.allowedInstrRoot(), vm.parseJsonBytes32(inputJson, ".initialAllowedInstrRoot"));
        assertEq(module.maxPositionIncreaseLossBps(), vm.parseJsonUint(inputJson, ".initialMaxPositionIncreaseLossBps"));
        assertEq(module.maxPositionDecreaseLossBps(), vm.parseJsonUint(inputJson, ".initialMaxPositionDecreaseLossBps"));
        assertEq(module.instrCooldownDuration(), vm.parseJsonUint(inputJson, ".initialInstrCooldownDuration"));
        assertEq(module.maxSwapLossBps(), vm.parseJsonUint(inputJson, ".initialMaxSwapLossBps"));
        assertEq(module.swapCooldownDuration(), vm.parseJsonUint(inputJson, ".initialSwapCooldownDuration"));
        assertFalse(module.paused());
        assertFalse(module.suspendedByProvider());
    }

    /// @dev With `amSetup` false, every function is expected restricted to ADMIN_ROLE, the AccessManager's default.
    function _assertAMFunctionRoles(
        AccessManagerUpgradeable accessManager,
        MakinaXInfra memory infra,
        uint16[] memory bridgeIds,
        address[] memory bridgeEncoders,
        bool amSetup
    ) internal view {
        uint64 adminRole = accessManager.ADMIN_ROLE();
        uint64 upgradeRole = amSetup ? Roles.INFRA_UPGRADE_ROLE : adminRole;
        uint64 configRole = amSetup ? Roles.INFRA_CONFIG_ROLE : adminRole;
        uint64 deploymentRole = amSetup ? Roles.STRATEGY_DEPLOYMENT_ROLE : adminRole;

        // Transparent proxy admins' upgradeAndCall is guarded by INFRA_UPGRADE_ROLE
        assertEq(
            accessManager.getTargetFunctionRole(
                getProxyAdmin(address(accessManager)), ProxyAdmin.upgradeAndCall.selector
            ),
            upgradeRole
        );
        assertEq(
            accessManager.getTargetFunctionRole(
                getProxyAdmin(address(infra.registry)), ProxyAdmin.upgradeAndCall.selector
            ),
            upgradeRole
        );
        assertEq(
            accessManager.getTargetFunctionRole(
                getProxyAdmin(address(infra.moduleFactory)), ProxyAdmin.upgradeAndCall.selector
            ),
            upgradeRole
        );

        // MakinaXRegistry component setters are guarded by INFRA_UPGRADE_ROLE
        bytes4[4] memory registryComponentSelectors = [
            MakinaXRegistry.setModuleFactory.selector,
            MakinaXRegistry.setModuleImplementation.selector,
            MakinaXRegistry.setFlashLoanModule.selector,
            MakinaXRegistry.setBridgeEncoder.selector
        ];
        for (uint256 i; i < registryComponentSelectors.length; ++i) {
            assertEq(
                accessManager.getTargetFunctionRole(address(infra.registry), registryComponentSelectors[i]), upgradeRole
            );
        }

        // MakinaXRegistry fee collector setter is guarded by INFRA_CONFIG_ROLE
        assertEq(
            accessManager.getTargetFunctionRole(address(infra.registry), MakinaXRegistry.setFeeCollector.selector),
            configRole
        );

        // ModuleFactory deployment functions are guarded by STRATEGY_DEPLOYMENT_ROLE
        bytes4[2] memory factoryDeploySelectors =
            [ModuleFactory.createModule.selector, ModuleFactory.setFreeDeployment.selector];
        for (uint256 i; i < factoryDeploySelectors.length; ++i) {
            assertEq(
                accessManager.getTargetFunctionRole(address(infra.moduleFactory), factoryDeploySelectors[i]),
                deploymentRole
            );
        }

        // ModuleFactory config setters are guarded by INFRA_CONFIG_ROLE
        bytes4[2] memory factoryConfigSelectors =
            [ModuleFactory.setDefaultProvider.selector, ModuleFactory.setDefaultSwapFeeRate.selector];
        for (uint256 i; i < factoryConfigSelectors.length; ++i) {
            assertEq(
                accessManager.getTargetFunctionRole(address(infra.moduleFactory), factoryConfigSelectors[i]), configRole
            );
        }

        // Every deployed bridge encoder is guarded as well
        for (uint256 i; i < bridgeIds.length; ++i) {
            _assertBridgeEncoderAMFunctionRoles(accessManager, bridgeIds[i], bridgeEncoders[i], upgradeRole, configRole);
        }
    }

    function _assertBridgeEncoderAMFunctionRoles(
        AccessManagerUpgradeable accessManager,
        uint16 bridgeId,
        address encoder,
        uint64 upgradeRole,
        uint64 configRole
    ) internal view {
        // The encoder's transparent proxy admin upgradeAndCall is guarded by INFRA_UPGRADE_ROLE
        assertEq(
            accessManager.getTargetFunctionRole(getProxyAdmin(encoder), ProxyAdmin.upgradeAndCall.selector), upgradeRole
        );

        bytes4[] memory encoderSetterSelectors;
        if (bridgeId == ACROSS_V4_BRIDGE_ID) {
            encoderSetterSelectors = new bytes4[](2);
            encoderSetterSelectors[0] = AcrossV4BridgeEncoder.addRoute.selector;
            encoderSetterSelectors[1] = AcrossV4BridgeEncoder.removeRoute.selector;
        } else if (bridgeId == LAYER_ZERO_V2_BRIDGE_ID) {
            encoderSetterSelectors = new bytes4[](3);
            encoderSetterSelectors[0] = LayerZeroV2BridgeEncoder.setLzEndpointId.selector;
            encoderSetterSelectors[1] = LayerZeroV2BridgeEncoder.addOft.selector;
            encoderSetterSelectors[2] = LayerZeroV2BridgeEncoder.removeOft.selector;
        } else if (bridgeId == CCTP_V2_BRIDGE_ID) {
            encoderSetterSelectors = new bytes4[](1);
            encoderSetterSelectors[0] = CctpV2BridgeEncoder.setCctpDomain.selector;
        } else {
            revert("unsupported bridgeId");
        }

        // The encoder setters are guarded by INFRA_CONFIG_ROLE
        for (uint256 i; i < encoderSetterSelectors.length; ++i) {
            assertEq(accessManager.getTargetFunctionRole(encoder, encoderSetterSelectors[i]), configRole);
        }
    }

    function _assertAMRoleGrants(AccessManagerUpgradeable accessManager, string memory inputJson) internal view {
        uint64 adminRole = accessManager.ADMIN_ROLE();

        // The super admin is granted ADMIN_ROLE with the configured execution delay
        address superAdmin = vm.parseJsonAddress(inputJson, ".superAdminRoleGrant.account");
        uint32 superAdminDelay = uint32(vm.parseJsonUint(inputJson, ".superAdminRoleGrant.executionDelay"));
        (bool isMember, uint32 executionDelay) = accessManager.hasRole(adminRole, superAdmin);
        assertTrue(isMember);
        assertEq(executionDelay, superAdminDelay);

        // The other role grants are applied
        uint256 len;
        while (vm.keyExistsJson(inputJson, string.concat(".otherRoleGrants[", vm.toString(len), "]"))) {
            string memory base = string.concat(".otherRoleGrants[", vm.toString(len), "]");
            uint64 roleId = uint64(vm.parseJsonUint(inputJson, string.concat(base, ".roleId")));
            address account = vm.parseJsonAddress(inputJson, string.concat(base, ".account"));
            uint32 expectedDelay = uint32(vm.parseJsonUint(inputJson, string.concat(base, ".executionDelay")));
            (isMember, executionDelay) = accessManager.hasRole(roleId, account);
            assertTrue(isMember);
            assertEq(executionDelay, expectedDelay);
            ++len;
        }
        assertTrue(len > 0);
    }

    function _assertRoleGuardians(AccessManagerUpgradeable accessManager) internal view {
        assertEq(accessManager.getRoleGuardian(Roles.INFRA_CONFIG_ROLE), Roles.GUARDIAN_ROLE);
        assertEq(accessManager.getRoleGuardian(Roles.STRATEGY_DEPLOYMENT_ROLE), Roles.GUARDIAN_ROLE);
        assertEq(accessManager.getRoleGuardian(Roles.INFRA_UPGRADE_ROLE), Roles.GUARDIAN_ROLE);
    }

    /// @dev Checks that `deployer` holds exactly ADMIN_ROLE, INFRA_CONFIG_ROLE and INFRA_UPGRADE_ROLE, with no delay, so
    ///      that renouncing these leaves it no role.
    function _assertKeepsInfraSetupAccess(AccessManagerUpgradeable accessManager, address deployer) internal view {
        uint64[3] memory keptRoles = [accessManager.ADMIN_ROLE(), Roles.INFRA_CONFIG_ROLE, Roles.INFRA_UPGRADE_ROLE];
        for (uint256 i; i < keptRoles.length; ++i) {
            (bool isMember, uint32 executionDelay) = accessManager.hasRole(keptRoles[i], deployer);
            assertTrue(isMember);
            assertEq(executionDelay, 0);
        }

        uint64[2] memory otherRoles = [Roles.STRATEGY_DEPLOYMENT_ROLE, Roles.GUARDIAN_ROLE];
        for (uint256 i; i < otherRoles.length; ++i) {
            (bool isMember,) = accessManager.hasRole(otherRoles[i], deployer);
            assertFalse(isMember);
        }
    }

    function _bridgesTargetsLength(string memory inputJson) internal view returns (uint256 len) {
        while (vm.keyExistsJson(inputJson, string.concat(".bridgesTargets[", vm.toString(len), "]"))) {
            ++len;
        }
    }

    /// @dev Input and output records of the test deployments, named after the forked chain.
    function _testFilename() internal returns (string memory) {
        return string.concat(getChain(ETHEREUM_CHAIN_ID).name, "-Test.json");
    }

    function _freeTestFilename() internal returns (string memory) {
        return string.concat("Free-", getChain(ETHEREUM_CHAIN_ID).name, "-Test.json");
    }

    /// @dev A committed test record under `outputs/`. Test deployments are deterministic, so they match the records
    ///      without rewriting them. A failing comparison means the record must be regenerated, by running the
    ///      script with that output filename.
    function _record(string memory dir, string memory filename) internal view returns (string memory) {
        return vm.readFile(string.concat(vm.projectRoot(), "/script/deploy/outputs/", dir, "/", filename));
    }
}
