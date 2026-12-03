// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import "@openzeppelin/contracts/governance/TimelockController.sol";

/**
 * @title SilkenTimelock
 * @notice TimelockController — адмін SCC (до зрізу W1).
 * @dev Кожна адмін-операція на SCC (видача ролей) проходить через 48-годинну затримку
 *      у публічній черзі. Пропонує й скасовує Safe (bootstrap), виконати може будь-хто.
 *
 *      Pipeline (з W4): Safe (PROPOSER) → SilkenTimelock (48h) → SCC admin ops.
 *      On-chain DAO (SilkenGovernor, ProtocolParameters, SFC) знято зрізом W4 (2026-12-03).
 *
 *      pause() на SCC НЕ проходить через Timelock — потрібна миттєва реакція при exploits.
 *
 * @custom:security-contact security@silkennet.com
 */
contract SilkenTimelock is TimelockController {
    /// @notice Мінімальна затримка Timelock: 48 годин.
    /// @dev Достатньо для виявлення шкідливих пропозицій та організації veto.
    ///      Занадто коротко → ризик пропустити атаку; занадто довго → повільна реакція.
    uint256 public constant MIN_DELAY_HOURS = 48;

    /// @notice Конструктор SilkenTimelock.
    /// @param proposers Масив адрес з правом пропозиції (з W4 — Safe; Governor знято).
    /// @param executors Масив адрес з правом виконання. address(0) = будь-хто може execute після delay.
    /// @param admin Адміністратор Timelock. Рекомендовано: address(0) для immutable governance,
    ///              або Gnosis Safe multisig для bootstrap period.
    constructor(address[] memory proposers, address[] memory executors, address admin)
        TimelockController(
            MIN_DELAY_HOURS * 1 hours, // minDelay = 48 hours
            proposers,
            executors,
            admin
        )
        // solhint-disable-next-line no-empty-blocks

    {}
}
