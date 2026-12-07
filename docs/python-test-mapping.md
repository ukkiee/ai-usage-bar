# 옛 Python 시험 → Swift 시험 대응표

옛 Python 폴러의 시험 11개 파일(`tests/test_*.py`)에 있던 시험 함수마다, 같은 동작을 지키는 Swift 시험(B1, `swift test`) 또는 옮기지 않은 이유를 적는다. Python 파일은 이 표를 만든 뒤 저장소에서 지웠다. 원문은 커밋 `96fd6e6` 의 `tests/` 에 있다.

- Python 줄 번호는 `96fd6e6` 기준이다. Swift 위치는 `tests/UsageCoreTests/` 안의 `파일:줄` 이다.
- **옮김**: 같은 동작을 Swift 시험이 단언한다. 규칙이 바뀐 사례는 바뀐 규칙대로 단언하고 비고에 적었다.
- **안 옮김**: 새 앱에 그 기능이 없거나 규칙이 달라 옮길 대상이 없다. 가까운 Swift 시험이 있으면 참고로 적었다.
- `test_entry_point.py`·`test_hidden_models.py` 는 새 앱에 해당 기능(Python 진입점, 모델 이름별 숨김·`toggle.sh`)이 없어 사례 모두 옮기지 않았다(명세 4.13).

## 요약

| 파일 | 시험 함수 | 옮김 | 안 옮김 |
|---|---|---|---|
| `test_claude_credentials.py` | 13 | 13 | 0 |
| `test_claude_homes.py` | 14 | 11 | 3 |
| `test_codex_credentials.py` | 17 | 15 | 2 |
| `test_codex_homes.py` | 12 | 8 | 4 |
| `test_codex_reading.py` | 25 | 20 | 5 |
| `test_delegated_refresh.py` | 22 | 18 | 4 |
| `test_entry_point.py` | 9 | 0 | 9 |
| `test_hidden_models.py` | 21 | 0 | 21 |
| `test_menubar.py` | 22 | 12 | 10 |
| `test_stale_reading.py` | 28 | 23 | 5 |
| `test_usage_reading.py` | 56 | 39 | 17 |
| 합계 | 239 | 159 | 80 |

## test_claude_credentials.py

| 줄 | Python 시험 | 결과 | Swift 시험 (파일:줄) | 비고 |
|---|---|---|---|---|
| 81 | ClaudeReadTokenTest.test_the_keychain_is_the_first_place_we_look | 옮김 | `ClaudeCredentialTests.swift:33` ClaudeCredentialTests.onATieTheKeychainAnswers |  |
| 88 | ClaudeReadTokenTest.test_a_fresher_file_store_wins_over_an_expired_keychain_item | 옮김 | `ClaudeCredentialTests.swift:42` ClaudeCredentialTests.aFileStoreThatExpiresLaterWinsOverTheKeychain |  |
| 98 | ClaudeReadTokenTest.test_a_fresher_keychain_item_wins_over_the_file_store | 옮김 | `ClaudeCredentialTests.swift:51` ClaudeCredentialTests.aKeychainItemThatExpiresLaterWinsOverTheFileStore |  |
| 104 | ClaudeReadTokenTest.test_a_file_store_with_no_expiry_cannot_displace_the_keychain | 옮김 | `ClaudeCredentialTests.swift:60` ClaudeCredentialTests.aFileStoreWithNoExpiryCannotDisplaceTheKeychain |  |
| 112 | ClaudeReadTokenTest.test_a_broken_file_store_leaves_the_keychain_answer_standing | 옮김 | `ClaudeCredentialTests.swift:69` ClaudeCredentialTests.aBrokenFileStoreLeavesTheKeychainAnswerStanding |  |
| 118 | ClaudeReadTokenTest.test_the_file_store_answers_when_the_keychain_has_no_item | 옮김 | `ClaudeCredentialTests.swift:78` ClaudeCredentialTests.theFileStoreAnswersWhenTheKeychainHasNoItem |  |
| 123 | ClaudeReadTokenTest.test_a_keychain_blob_without_the_oauth_field_falls_through | 옮김 | `ClaudeCredentialTests.swift:86` ClaudeCredentialTests.aKeychainBlobWithoutTheOAuthFieldFallsThroughToTheFile |  |
| 128 | ClaudeReadTokenTest.test_keychain_output_we_cannot_read_falls_through | 옮김 | `ClaudeCredentialTests.swift:95` ClaudeCredentialTests.keychainOutputThatIsNotJSONFallsThroughToTheFile |  |
| 133 | ClaudeReadTokenTest.test_neither_store_holding_it_reads_as_absent | 옮김 | `ClaudeCredentialTests.swift:109` ClaudeCredentialTests.withNoCredentialAnywhereTheFolderIsNoAccountAndNothingIsRequested | 인자 "absent". 규칙 바뀜: 로그인 정보가 없으면 계정 자체가 아님(4.2) |
| 139 | ClaudeReadTokenTest.test_a_file_store_we_cannot_read_reads_as_absent | 옮김 | `ClaudeCredentialTests.swift:109` ClaudeCredentialTests.withNoCredentialAnywhereTheFolderIsNoAccountAndNothingIsRequested | 인자 "unreadable" |
| 147 | ClaudeReadTokenTest.test_a_file_store_without_the_oauth_field_reads_as_absent | 옮김 | `ClaudeCredentialTests.swift:109` ClaudeCredentialTests.withNoCredentialAnywhereTheFolderIsNoAccountAndNothingIsRequested | 인자 "no oauth field" |
| 153 | ClaudeReadTokenTest.test_a_keychain_prompt_is_not_answered_by_the_file_store | 옮김 | `ClaudeCredentialTests.swift:124` ClaudeCredentialTests.aBlockedKeychainReadIsNotAnsweredByTheFileStore<br>`ClaudeCredentialTests.swift:233` SecurityCLIKeychainTests.aReadThatTimesOutIsBlockedRatherThanMissing |  |
| 164 | ClaudeCredentialWriteTest.test_reading_the_file_store_never_writes_it_back | 옮김 | `ClaudeCredentialTests.swift:157` ClaudeCredentialTests.readingNeverWritesAClaudeCredential | 저장소 5사례(AC-5) |

## test_claude_homes.py

| 줄 | Python 시험 | 결과 | Swift 시험 (파일:줄) | 비고 |
|---|---|---|---|---|
| 46 | ClaudeHomesTest.test_without_the_setting_only_the_default_home_is_polled | 안 옮김 | 참고: `AccountDiscoveryTests.swift:89` AccountDiscoveryTests.theDefaultAccountsAreExactlyTheStandardHomes | 환경 변수 RUNCAT_CLAUDE_HOMES 가 없어짐. 홈을 자동으로 찾음(4.2) |
| 51 | ClaudeHomesTest.test_the_default_home_keeps_no_name_and_the_others_are_named_after_their_directory | 옮김 | `AccountSettingsTests.swift:23` AccountSettingsTests.theDefaultAccountsWearNoBadgeAndTheOthersTheFirstLetterOfTheirName<br>`AccountDiscoveryTests.swift:89` AccountDiscoveryTests.theDefaultAccountsAreExactlyTheStandardHomes | 규칙 바뀜: 기본 계정도 이름("claude")이 있고 배지가 없음(4.2) |
| 58 | ClaudeHomesTest.test_a_home_named_twice_is_polled_once | 옮김 | `AccountDiscoveryTests.swift:72` AccountDiscoveryTests.ofTwoPathsToOneFolderTheOneThatIsNotALinkStays<br>`AccountDiscoveryTests.swift:16` AccountDiscoveryTests.theMeasuredHomeHoldsFourAccountsAndTheLinkIsADuplicate |  |
| 63 | ClaudeHomesTest.test_a_tilde_is_expanded_because_launchd_never_does | 안 옮김 | 없음 | 사람이 경로를 적는 설정이 없음(launchd 환경 변수 없음) |
| 68 | ClaudeHomesTest.test_a_symlinked_home_keeps_the_path_it_was_named_by | 옮김 | `OldPollerCaseTests.swift:16` OldPollerCaseTests.aLinkedClaudeHomeIsReadUnderTheItemNamedAfterTheLinksPath |  |
| 76 | ClaudeHomesTest.test_a_label_names_the_account_without_changing_which_keychain_item_is_read | 옮김 | `OldPollerCaseTests.swift:32` OldPollerCaseTests.aNameTheUserGaveLeavesTheKeychainItemAlone<br>`AccountSettingsTests.swift:65` AccountSettingsTests.aNewNameLeavesTheBadgeAsItWas |  |
| 86 | ClaudeHomesTest.test_the_default_home_is_named_after_its_directory_too | 옮김 | `AccountSettingsTests.swift:23` AccountSettingsTests.theDefaultAccountsWearNoBadgeAndTheOthersTheFirstLetterOfTheirName | 이름 "claude" 단언. 로그 태그 문구는 옮기지 않음 |
| 92 | ClaudeHomesTest.test_everything_a_home_keeps_sits_inside_it | 안 옮김 | 없음 | 규칙 바뀜: 앱이 남기는 파일은 홈이 아니라 앱 상태 폴더에 계정 id로 둠(4.12) |
| 100 | KeychainServiceTest.test_the_default_home_uses_the_bare_item_name | 옮김 | `ClaudeCredentialTests.swift:176` ClaudeCredentialTests.theDefaultAccountUsesTheBareServiceName |  |
| 104 | KeychainServiceTest.test_another_home_uses_the_item_claude_code_names_after_its_path | 옮김 | `ClaudeCredentialTests.swift:184` ClaudeCredentialTests.anotherHomeAddsTheFirstEightHexDigitsOfTheSHA256OfItsPath | 개인 홈 경로 고정값 대신 가짜 경로로 계산한 기대값 |
| 111 | KeychainServiceTest.test_the_keychain_is_asked_for_the_homes_own_item | 옮김 | `ClaudeCredentialTests.swift:199` ClaudeCredentialTests.theCredentialStoreAsksTheKeychainUnderTheHashedNameForAnotherHome<br>`OldPollerCaseTests.swift:32` OldPollerCaseTests.aNameTheUserGaveLeavesTheKeychainItemAlone |  |
| 178 | TwoHomesPollTest.test_each_home_writes_its_own_accounts_usage_to_its_own_card | 옮김 | `MultiAccountTests.swift:41` MultiAccountTests.everyAccountShowsItsLogoBadgeAndWeeklyShareLeftInTheFirstOrder | 카드 파일 대신 계정마다 메뉴바 칸 한 자리 |
| 184 | TwoHomesPollTest.test_every_home_names_its_directory_in_the_first_row | 옮김 | `AccountSettingsTests.swift:23` AccountSettingsTests.theDefaultAccountsWearNoBadgeAndTheOthersTheFirstLetterOfTheirName<br>`PanelModelTests.swift:301` PanelModelTests.FromTheEngine.everyAccountHasAHeadOfNameEmailAndPlanInTheUsersOrder | 카드 첫 줄 대신 패널 머리의 이름 |
| 194 | TwoHomesPollTest.test_a_recovered_card_keeps_the_name_of_its_home | 옮김 | `OldPollerCaseTests.swift:52` OldPollerCaseTests.aFailedReadKeepsTheAccountsNameAndItsLastReading | 로그 문구는 옮기지 않음 |

## test_codex_credentials.py

| 줄 | Python 시험 | 결과 | Swift 시험 (파일:줄) | 비고 |
|---|---|---|---|---|
| 66 | CodexPersistRotationTest.test_writes_rotation_and_preserves_unrelated_fields | 옮김 | `CodexTokenRefreshTests.swift:96` CodexTokenRefreshTests.theRotatedLoginIsSavedAndEveryOtherFieldStays<br>`CodexTokenRefreshTests.swift:183` CodexTokenRefreshTests.anAnswerWithoutAnIdTokenKeepsTheStoredOne | 회전·다른 칸 보존은 첫 시험(응답의 새 `id_token` 으로 교체). 응답에 없는 `id_token` 보존은 둘째 시험 |
| 75 | CodexPersistRotationTest.test_keeps_stored_refresh_when_server_returned_none | 옮김 | `CodexTokenRefreshTests.swift:172` CodexTokenRefreshTests.anAnswerWithoutARefreshTokenKeepsTheStoredOne |  |
| 82 | CodexPersistRotationTest.test_raises_when_auth_file_is_unreadable | 옮김 | `CodexTokenRefreshTests.swift:240` CodexTokenRefreshTests.anAuthFileUnreadableAtWriteBackIsALostRotationToo |  |
| 88 | CodexPersistRotationTest.test_raises_when_auth_file_is_missing | 안 옮김 | 참고: `CodexTokenRefreshTests.swift:240` CodexTokenRefreshTests.anAuthFileUnreadableAtWriteBackIsALostRotationToo | 같은 분기(다시 읽기 실패 → 잃은 회전)를 옆 시험이 덮음. auth.json 이 없으면 계정이 아니라 갱신 단계에 오지 않음(4.2) |
| 94 | CodexPersistRotationTest.test_raises_when_the_write_itself_fails | 옮김 | `CodexTokenRefreshTests.swift:215` CodexTokenRefreshTests.aRotationThatCannotBeSavedLeavesOnlyFingerprintsAndReadsExpired | 폴더 0555로 쓰기 실패 |
| 100 | CodexPersistRotationTest.test_concurrent_rotation_is_distinguishable_and_does_not_clobber | 옮김 | `CodexTokenRefreshTests.swift:196` CodexTokenRefreshTests.aRotationByCodexMeanwhileWinsAndItsTokenIsUsed |  |
| 112 | CodexRotationLossMarkerTest.test_marker_records_a_fingerprint_not_the_token | 옮김 | `CodexTokenRefreshTests.swift:215` CodexTokenRefreshTests.aRotationThatCannotBeSavedLeavesOnlyFingerprintsAndReadsExpired |  |
| 119 | CodexRotationLossMarkerTest.test_still_lost_while_the_dead_credential_is_stored | 옮김 | `CodexTokenRefreshTests.swift:256` CodexTokenRefreshTests.aLaterRefreshDoesNotSpendTheDeadLoginAgain |  |
| 124 | CodexRotationLossMarkerTest.test_marker_clears_once_the_credential_changes | 옮김 | `CodexTokenRefreshTests.swift:291` CodexTokenRefreshTests.aNewLoginClearsTheLostRotation |  |
| 131 | CodexRotationLossMarkerTest.test_no_marker_means_nothing_is_lost | 옮김 | `CodexTokenRefreshTests.swift:43` CodexTokenRefreshTests.aTokenWithThreeHundredSecondsLeftIsRefreshed | 기록 없이 갱신 요청이 나감 |
| 160 | CodexPollRotationTest.test_stops_and_reports_when_rotation_cannot_be_saved | 옮김 | `CodexTokenRefreshTests.swift:215` CodexTokenRefreshTests.aRotationThatCannotBeSavedLeavesOnlyFingerprintsAndReadsExpired | 사용량 요청 0회 |
| 178 | CodexPollRotationTest.test_records_the_loss_so_later_runs_stay_loud | 옮김 | `CodexTokenRefreshTests.swift:256` CodexTokenRefreshTests.aLaterRefreshDoesNotSpendTheDeadLoginAgain |  |
| 186 | CodexPollRotationTest.test_a_lost_rotation_still_decays_the_card | 옮김 | `CodexTokenRefreshTests.swift:215` CodexTokenRefreshTests.aRotationThatCannotBeSavedLeavesOnlyFingerprintsAndReadsExpired | 규칙 바뀜: 로그인 만료 상태로 보임. decay는 공통 Stale 규칙 |
| 193 | CodexPollRotationTest.test_a_total_write_failure_reports_even_though_it_cannot_record | 안 옮김 | 없음 | 상태 폴더 쓰기까지 막는 가짜가 없음. 코드는 기록 실패를 로그로 남김(Sources/UsageCore/Codex/CodexTokenRefreshLoss.swift) |
| 204 | CodexPollRotationTest.test_a_later_run_refuses_before_burning_another_refresh | 옮김 | `CodexTokenRefreshTests.swift:256` CodexTokenRefreshTests.aLaterRefreshDoesNotSpendTheDeadLoginAgain |  |
| 216 | CodexPollRotationTest.test_concurrent_rotation_carries_on_with_the_stored_token | 옮김 | `CodexTokenRefreshTests.swift:196` CodexTokenRefreshTests.aRotationByCodexMeanwhileWinsAndItsTokenIsUsed |  |
| 234 | CodexPollRotationTest.test_a_non_dict_refresh_response_degrades_instead_of_exploding | 옮김 | `CodexTokenRefreshTests.swift:311` CodexTokenRefreshTests.anAnswerThatIsNotAnObjectFallsBackToTheExistingToken |  |

## test_codex_homes.py

| 줄 | Python 시험 | 결과 | Swift 시험 (파일:줄) | 비고 |
|---|---|---|---|---|
| 45 | CodexHomesTest.test_without_the_setting_only_the_default_home_is_polled | 안 옮김 | 참고: `AccountDiscoveryTests.swift:89` AccountDiscoveryTests.theDefaultAccountsAreExactlyTheStandardHomes | 환경 변수 RUNCAT_CODEX_HOMES 가 없어짐. 홈을 자동으로 찾음(4.2) |
| 50 | CodexHomesTest.test_each_named_home_is_polled_in_order | 옮김 | `AccountSettingsTests.swift:32` AccountSettingsTests.theFirstOrderIsClaudeDefaultThenClaudeByNameThenTheSameForCodex | 규칙 바뀜: 설정 순서 대신 기본 → 이름순, 드래그로 바꿈(4.2) |
| 55 | CodexHomesTest.test_the_default_home_keeps_no_name_and_the_others_are_named_after_their_directory | 옮김 | `AccountSettingsTests.swift:23` AccountSettingsTests.theDefaultAccountsWearNoBadgeAndTheOthersTheFirstLetterOfTheirName |  |
| 60 | CodexHomesTest.test_a_home_named_twice_is_polled_once | 옮김 | `AccountDiscoveryTests.swift:72` AccountDiscoveryTests.ofTwoPathsToOneFolderTheOneThatIsNotALinkStays<br>`AccountDiscoveryTests.swift:79` AccountDiscoveryTests.whenEveryPathIsALinkTheFirstByNameStays<br>`LoginCopyTests.swift:49` LoginCopyTests.theSameFolderUnderTwoNamesIsOneAccountNotTwoCopies |  |
| 66 | CodexHomesTest.test_a_label_names_the_account_on_the_card | 옮김 | `AccountSettingsTests.swift:65` AccountSettingsTests.aNewNameLeavesTheBadgeAsItWas<br>`SettingsWindowTests.swift:141` SettingsWindowTests.aNewNameIsSavedAndABlankOneGoesBackToTheFolderName | 라벨=경로 문법 대신 설정 창 ⓘ 팝오버 이름 칸(4.9) |
| 73 | CodexHomesTest.test_an_entry_with_a_label_but_no_path_is_ignored | 안 옮김 | 없음 | 라벨=경로 설정 문법이 없어짐 |
| 76 | CodexHomesTest.test_a_tilde_is_expanded_because_launchd_never_does | 안 옮김 | 없음 | 사람이 경로를 적는 설정이 없음(launchd 환경 변수 없음) |
| 81 | CodexHomesTest.test_everything_a_home_keeps_sits_beside_its_own_auth_json | 안 옮김 | 없음 | 규칙 바뀜: 앱 상태 폴더에 둠(4.12). 홈에 쓰는 것은 auth.json 갱신 저장뿐 |
| 132 | TwoHomesPollTest.test_each_home_writes_its_own_accounts_usage_to_its_own_card | 옮김 | `CodexUsageTests.swift:228` CodexUsageTests.eachHomeIsReadWithItsOwnLoginAndKeepsItsOwnReading |  |
| 138 | TwoHomesPollTest.test_every_home_names_its_directory_in_the_first_row | 옮김 | `CodexUsageTests.swift:228` CodexUsageTests.eachHomeIsReadWithItsOwnLoginAndKeepsItsOwnReading<br>`AccountSettingsTests.swift:23` AccountSettingsTests.theDefaultAccountsWearNoBadgeAndTheOthersTheFirstLetterOfTheirName |  |
| 146 | TwoHomesPollTest.test_each_home_keeps_its_own_reading | 옮김 | `CodexUsageTests.swift:228` CodexUsageTests.eachHomeIsReadWithItsOwnLoginAndKeepsItsOwnReading |  |
| 153 | TwoHomesPollTest.test_a_recovered_card_keeps_the_name_of_its_home | 옮김 | `OldPollerCaseTests.swift:52` OldPollerCaseTests.aFailedReadKeepsTheAccountsNameAndItsLastReading |  |

## test_codex_reading.py

| 줄 | Python 시험 | 결과 | Swift 시험 (파일:줄) | 비고 |
|---|---|---|---|---|
| 137 | CodexReadingTest.test_a_window_is_identified_by_its_length_never_by_anything_on_screen | 옮김 | `CodexUsageTests.swift:77` CodexUsageTests.aWindowIsKnownByItsLengthNotByWhichSlotItCameIn |  |
| 142 | CodexReadingTest.test_codex_and_claude_call_the_same_window_the_same_thing | 옮김 | `CodexUsageTests.swift:77` CodexUsageTests.aWindowIsKnownByItsLengthNotByWhichSlotItCameIn<br>`CodexUsageTests.swift:41` CodexUsageTests.theMeasuredSampleIsOneWeeklyWindowWithNothingLeftOnPro5xWithOneCredit | id "weekly" |
| 145 | CodexReadingTest.test_an_unfamiliar_window_length_keeps_its_length_as_its_identity | 옮김 | `CodexUsageTests.swift:89` CodexUsageTests.aWindowOfAnotherLengthIsNamedByItsLength |  |
| 153 | CodexReadingTest.test_an_unfamiliar_length_is_labelled_in_the_largest_unit_that_divides_it | 옮김 | `CodexUsageTests.swift:89` CodexUsageTests.aWindowOfAnotherLengthIsNamedByItsLength | 규칙 바뀜: "5d/3h/20m" → "5일/3시간/20분" |
| 159 | CodexReadingTest.test_a_window_with_no_length_has_no_identity_to_carry | 옮김 | `CodexUsageTests.swift:114` CodexUsageTests.aWindowWithNoLengthOrNoShareIsLeftOut |  |
| 165 | CodexReadingTest.test_a_window_without_a_numeric_share_is_left_out | 옮김 | `CodexUsageTests.swift:114` CodexUsageTests.aWindowWithNoLengthOrNoShareIsLeftOut |  |
| 170 | CodexReadingTest.test_a_missing_window_is_simply_absent | 옮김 | `CodexUsageTests.swift:108` CodexUsageTests.aNullWindowIsNoWindow |  |
| 174 | CodexReadingTest.test_the_reading_records_the_provider_and_the_plan | 옮김 | `CodexUsageTests.swift:131` CodexUsageTests.theReadingRecordsItsProviderItsPlanAndWhenItWasTaken<br>`CodexUsageTests.swift:143` CodexUsageTests.thePlanIsNamedFromItsType | provider·플랜·`captured_at` 은 첫 시험. 다른 플랜 이름은 둘째 시험 |
| 183 | CodexResetValidationTest.test_a_reset_in_milliseconds_is_discarded | 옮김 | `CodexUsageTests.swift:166` CodexUsageTests.anImplausibleResetIsDroppedButTheWindowStays | 인자 사례 |
| 190 | CodexResetValidationTest.test_a_relative_reset_is_discarded | 옮김 | `CodexUsageTests.swift:166` CodexUsageTests.anImplausibleResetIsDroppedButTheWindowStays | 인자 사례 |
| 197 | CodexResetValidationTest.test_a_reset_that_is_not_a_number_is_discarded | 옮김 | `CodexUsageTests.swift:166` CodexUsageTests.anImplausibleResetIsDroppedButTheWindowStays | 인자 사례. "plausible" 로그 단언은 옮기지 않음 |
| 202 | CodexResetValidationTest.test_a_plausible_reset_survives | 옮김 | `CodexUsageTests.swift:41` CodexUsageTests.theMeasuredSampleIsOneWeeklyWindowWithNothingLeftOnPro5xWithOneCredit | 재설정 1796188392 |
| 205 | CodexResetValidationTest.test_a_discarded_reset_is_never_persisted | 옮김 | `OldPollerCaseTests.swift:87` OldPollerCaseTests.aDiscardedCodexResetIsNeverStoredAndTheWindowNeverDecays |  |
| 219 | CodexCardTest.test_renders_exactly_the_card_the_poller_wrote | 안 옮김 | 없음 | RunCat 카드 서식이 새 앱에 없음 |
| 224 | CodexCardTest.test_renders_the_same_window_in_english | 안 옮김 | 없음 | 영어 UI는 범위 밖(11장) |
| 231 | CodexCardTest.test_two_windows_are_spaced_apart_the_way_claudes_are | 안 옮김 | 없음 | RunCat 카드 간격이 새 앱에 없음 |
| 241 | CodexCardTest.test_the_menu_bar_carries_the_session_and_weekly_windows | 안 옮김 | 참고: `PanelModelTests.swift:231` PanelModelTests.theMenuBarItemNamesEveryShownAccountAndItsWeeklyShareLeft | 규칙 바뀜: 메뉴바는 주간만(4.7) |
| 248 | CodexRecoveryTest.test_a_successful_poll_keeps_the_reading | 옮김 | `CodexUsageTests.swift:228` CodexUsageTests.eachHomeIsReadWithItsOwnLoginAndKeepsItsOwnReading |  |
| 254 | CodexRecoveryTest.test_recovery_rebuilds_the_card_from_the_decayed_stale_reading | 옮김 | `OldPollerCaseTests.swift:67` OldPollerCaseTests.aCodexReadingThatCouldNotBeReplacedDecaysWindowByWindow |  |
| 266 | CodexRecoveryTest.test_recovery_still_works_after_the_interface_language_changes | 안 옮김 | 없음 | 영어 UI·언어 전환이 없음(11장) |
| 274 | CodexRecoveryTest.test_the_obsolete_reset_state_file_is_treated_as_absent | 옮김 | `ReadingLifecycleTests.swift:76` ReadingLifecycleTests.aStoredFileThatIsNotAReadingReadsAsNoReading | 서비스 공통 시험 |
| 286 | CodexRecoveryTest.test_a_reset_that_fails_validation_keeps_the_one_already_persisted | 옮김 | `CodexUsageTests.swift:178` CodexUsageTests.aResetThatFailsCheckingKeepsTheOneAlreadyKnown |  |
| 298 | CodexRecoveryTest.test_a_response_with_no_windows_leaves_the_card_and_the_reading_alone | 옮김 | `CodexUsageTests.swift:190` CodexUsageTests.anAnswerWithNoWindowsKeepsThePreviousReading |  |
| 309 | CodexRecoveryTest.test_no_credential_at_all_recovers_rather_than_freezing_the_card | 옮김 | `CodexUsageTests.swift:217` CodexUsageTests.withNoAccessTokenNothingIsRequestedAndTheLoginReadsExpired | decay는 공통 시험(aCodexReadingThatCouldNotBeReplacedDecaysWindowByWindow) |
| 321 | CodexRecoveryTest.test_a_lost_rotation_recovers_rather_than_leaving_the_card_frozen | 옮김 | `CodexTokenRefreshTests.swift:215` CodexTokenRefreshTests.aRotationThatCannotBeSavedLeavesOnlyFingerprintsAndReadsExpired<br>`CodexTokenRefreshTests.swift:256` CodexTokenRefreshTests.aLaterRefreshDoesNotSpendTheDeadLoginAgain | 규칙 바뀜: 카드 재구성 대신 로그인 만료 상태. decay는 공통 시험 |

## test_delegated_refresh.py

| 줄 | Python 시험 | 결과 | Swift 시험 (파일:줄) | 비고 |
|---|---|---|---|---|
| 43 | KeysTest.test_nothing_is_typed_while_the_screen_is_still_changing | 안 옮김 | 참고: `DelegatedRefreshTests.swift:384` DelegatedRefreshTests.theTrustQuestionIsAnsweredYesThenStatusIsTyped | 옛 내부 키 판단 함수의 단위 시험. Swift에는 같은 단위 시험이 없고, 화면이 멈춘 뒤 키를 치는 흐름은 가짜 터미널 흐름 시험이 간접으로 거침 |
| 46 | KeysTest.test_the_trust_question_is_answered_yes_however_it_opens | 옮김 | `DelegatedRefreshTests.swift:384` DelegatedRefreshTests.theTrustQuestionIsAnsweredYesThenStatusIsTyped |  |
| 53 | KeysTest.test_the_trust_question_is_answered_only_once | 옮김 | `DelegatedRefreshTests.swift:384` DelegatedRefreshTests.theTrustQuestionIsAnsweredYesThenStatusIsTyped | Enter 한 번 뒤 /status |
| 62 | KeysTest.test_the_pointer_stops_moving_when_yes_never_comes | 옮김 | `DelegatedRefreshTests.swift:432` DelegatedRefreshTests.thePointerStopsMovingAfterThreeTriesWhenYesNeverComes |  |
| 68 | KeysTest.test_nothing_is_typed_at_a_blank_screen_however_long_it_waits | 옮김 | `DelegatedRefreshTests.swift:422` DelegatedRefreshTests.nothingIsTypedAtABlankScreenHoweverLongItWaits |  |
| 73 | KeysTest.test_without_a_trust_question_status_is_typed_once_boot_has_passed | 옮김 | `DelegatedRefreshTests.swift:442` DelegatedRefreshTests.withoutATrustQuestionStatusIsTypedOnceSixSecondsHavePassed |  |
| 143 | RunTest.test_it_trusts_the_folder_asks_for_status_and_reports_the_refresh | 옮김 | `DelegatedRefreshTests.swift:59` DelegatedRefreshTests.anExpiredLoginIsRefreshedByClaudeCodeAndReadAgain<br>`DelegatedRefreshTests.swift:103` DelegatedRefreshTests.claudeCodeRunsInSafeModeInTheEmptyProbeFolderWithTheCleanedEnvironment |  |
| 150 | RunTest.test_without_a_refresh_it_gives_up_at_the_deadline | 옮김 | `DelegatedRefreshTests.swift:409` DelegatedRefreshTests.withoutARefreshClaudeCodeIsStoppedAtFortySeconds |  |
| 157 | RunTest.test_a_process_that_ignores_sigterm_is_killed | 옮김 | `PTYLauncherTests.swift:86` PTYLauncherTests.aProgramThatIgnoresSigtermIsKilledWithEverythingItStarted<br>`DelegatedRefreshTests.swift:395` DelegatedRefreshTests.claudeCodeIsStoppedTwoSecondsAfterTheRefreshReadsBack |  |
| 163 | RunTest.test_a_process_that_exits_by_itself_is_reported_as_such | 옮김 | `DelegatedRefreshTests.swift:453` DelegatedRefreshTests.aClaudeCodeThatExitsByItselfIsReportedAsSuch |  |
| 218 | PolicyTest.test_an_expired_token_is_refreshed_by_claude_code_and_the_poll_goes_live | 옮김 | `DelegatedRefreshTests.swift:59` DelegatedRefreshTests.anExpiredLoginIsRefreshedByClaudeCodeAndReadAgain |  |
| 227 | PolicyTest.test_claude_code_runs_in_the_probe_folder_on_this_homes_config_dir | 옮김 | `DelegatedRefreshTests.swift:103` DelegatedRefreshTests.claudeCodeRunsInSafeModeInTheEmptyProbeFolderWithTheCleanedEnvironment |  |
| 235 | PolicyTest.test_a_refresh_that_does_not_come_falls_back_to_the_stale_reading | 옮김 | `DelegatedRefreshTests.swift:343` DelegatedRefreshTests.aRefreshThatDoesNotComeReadsExpired |  |
| 245 | PolicyTest.test_claude_code_is_started_at_most_once_per_cooldown | 옮김 | `DelegatedRefreshTests.swift:185` DelegatedRefreshTests.claudeCodeStartsAtMostOncePerThirtyMinutesPerHome |  |
| 257 | PolicyTest.test_an_attempt_that_never_finished_still_counts_toward_the_cooldown | 옮김 | `DelegatedRefreshTests.swift:306` DelegatedRefreshTests.anAttemptThatNeverFinishedStillCountsTowardTheThirtyMinutes |  |
| 264 | PolicyTest.test_a_valid_token_never_starts_claude_code | 옮김 | `DelegatedRefreshTests.swift:75` DelegatedRefreshTests.aValidLoginNeverStartsClaudeCode |  |
| 272 | PolicyTest.test_a_home_with_no_credential_at_all_never_starts_claude_code | 안 옮김 | 참고: `ClaudeCredentialTests.swift:109` ClaudeCredentialTests.withNoCredentialAnywhereTheFolderIsNoAccountAndNothingIsRequested | 로그인 정보 없는 폴더는 계정이 아니라 갱신 단계에 오지 않음(4.2·4.14) |
| 281 | PolicyTest.test_it_can_be_turned_off | 안 옮김 | 없음 | 끄기 스위치 RUNCAT_CLAUDE_REFRESH 가 명세에 없음 |
| 292 | PolicyTest.test_without_a_claude_command_it_says_so_and_waits_out_the_cooldown | 옮김 | `DelegatedRefreshTests.swift:331` DelegatedRefreshTests.withoutAClaudeCommandTheLoginReadsExpiredAndTheAttemptIsRecorded |  |
| 303 | SettingsTest.test_turning_it_off_takes_the_usual_spellings | 안 옮김 | 없음 | 끄기 스위치 RUNCAT_CLAUDE_REFRESH 가 명세에 없음 |
| 309 | SettingsTest.test_the_default_home_runs_without_a_config_dir | 옮김 | `DelegatedRefreshTests.swift:128` DelegatedRefreshTests.theDefaultAccountRunsWithoutAConfigDirectory |  |
| 318 | SettingsTest.test_variables_from_an_enclosing_session_are_dropped | 옮김 | `DelegatedRefreshTests.swift:103` DelegatedRefreshTests.claudeCodeRunsInSafeModeInTheEmptyProbeFolderWithTheCleanedEnvironment |  |

## test_entry_point.py

| 줄 | Python 시험 | 결과 | Swift 시험 (파일:줄) | 비고 |
|---|---|---|---|---|
| 26 | EntryPointTest.test_entry_point_still_lives_at_its_installed_path | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: launchd plist가 가리키던 runcat-poll.py 진입점이 없음(4.13, 앱은 묶은 .app 하나) |
| 32 | EntryPointTest.test_entry_point_binds_the_real_main | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: Python 진입점 파일이 없음 |
| 40 | EntryPointTest.test_entry_point_runs_a_full_poll | 안 옮김 | 참고: `DelegatedRefreshTests.swift:59` DelegatedRefreshTests.anExpiredLoginIsRefreshedByClaudeCodeAndReadAgain<br>`MultiAccountTests.swift:41` MultiAccountTests.everyAccountShowsItsLogoBadgeAndWeeklyShareLeftInTheFirstOrder | 새 앱에 해당 기능 없음: Python 진입점이 없음. 갱신 한 번의 흐름은 엔진 시험이 맡음 |
| 85 | EntryPointTest.test_entry_point_resolves_from_an_unrelated_working_directory | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: 작업 폴더와 무관한 .app 실행 파일 |
| 96 | EntryPointTest.test_entry_point_exits_with_the_status_main_returns | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: launchd가 한 번씩 띄우던 종료 코드가 없음(앱은 계속 실행) |
| 106 | MissingHomeTest.test_a_home_whose_directory_is_gone_is_skipped_and_said_so | 안 옮김 | 참고: `AddedFolderTests.swift:122` AddedFolderTests.anAddedFolderThatLostItsLoginIsNotAnAccountButStaysListed | 새 앱에 해당 기능 없음: 설정에 적은 홈 목록이 없고, 계정은 있는 폴더에서만 찾음(4.2). 직접 추가한 폴더가 로그인을 잃은 경우는 따로 시험됨 |
| 133 | ImportableImplementationTest.test_implementation_imports_and_works_without_path_machinery | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: Python 모듈 가져오기 규칙 |
| 142 | ImportableImplementationTest.test_implementation_name_has_no_hyphen | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: Python 모듈 파일 이름 규칙 |
| 147 | ImportableImplementationTest.test_implementation_is_not_a_second_executable_path | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: Python 실행 경로 규칙 |

## test_hidden_models.py

| 줄 | Python 시험 | 결과 | Swift 시험 (파일:줄) | 비고 |
|---|---|---|---|---|
| 61 | RenderTest.test_a_hidden_model_is_left_off_the_card | 안 옮김 | 참고: `PanelDisplayTests.swift:57` PanelDisplayTests.theModelLimitsSwitchTakesModelScopedWindowsOutOfEveryAccount | 새 앱에 해당 기능 없음: 모델 이름별 숨김이 없음. 대신 표시 설정 "모델별 주간 한도" 토글이 모델별 창 전부를 가림(4.8) |
| 67 | RenderTest.test_session_and_weekly_cannot_be_hidden | 안 옮김 | 참고: `PanelDisplayTests.swift:53` PanelDisplayTests.theLimitsSwitchTakesSessionWeeklyAndLengthWindowsOutOfEveryAccount | 새 앱에 해당 기능 없음: 규칙도 바뀌어 "5시간·주간 한도" 토글로 가릴 수 있음(4.8) |
| 74 | RenderTest.test_the_last_shown_window_still_closes_with_a_blank_line | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: RunCat 카드 서식 |
| 81 | SettingsTest.test_no_settings_file_hides_nothing | 안 옮김 | 참고: `PanelDisplayTests.swift:220` PanelDisplayTests.aFileFromBeforeTheSwitchesHasEveryItemOn | 새 앱에 해당 기능 없음: 모델 숨김 설정 파일(~/.config/runcat-ai-usage/settings.json)이 없음. 비슷한 규칙(옛 설정 파일에 없는 키만 켬, 저장된 키는 유지)은 따로 시험됨 |
| 84 | SettingsTest.test_a_settings_file_we_cannot_use_hides_nothing | 안 옮김 | 참고: `AccountSettingsTests.swift:126` AccountSettingsTests.aFileThatIsNotSettingsIsSetAsideAndReadsAsTheDefaults | 새 앱에 해당 기능 없음: 모델 숨김 설정 파일이 없음. 앱 설정 파일을 못 읽으면 `.bad` 로 옮기고 기본값 |
| 90 | SettingsTest.test_names_are_matched_without_case | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: 모델 이름을 입력받지 않음 |
| 97 | ToggleTest.test_a_toggle_hides_and_the_next_one_shows_again | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: toggle.sh 명령이 없음 |
| 101 | ToggleTest.test_a_toggle_keeps_the_rest_of_the_settings | 안 옮김 | 참고: `SettingsWriteTests.swift:72` SettingsWriteTests.twoOverlappingChangesBothStay | 새 앱에 해당 기능 없음: toggle.sh 명령이 없음. 설정을 고칠 때 다른 칸을 지키는 규칙은 따로 시험됨 |
| 109 | ToggleTest.test_the_card_hides_it_while_the_reading_keeps_it | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: 모델 이름별 숨김이 없음 |
| 143 | CommandTest.test_toggle_flips_the_setting_and_does_not_poll_itself | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: 폴러의 toggle 하위 명령이 없음 |
| 150 | CommandTest.test_toggling_twice_in_a_row_shows_both_times | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: 폴러의 toggle 하위 명령이 없음 |
| 166 | CommandTest.test_the_homes_come_from_the_installed_agent | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: launchd 에이전트의 홈 목록이 없음 |
| 175 | CommandTest.test_a_misspelled_model_is_refused_and_changes_nothing | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: 모델 이름을 입력받지 않음 |
| 182 | CommandTest.test_a_model_is_kept_under_the_name_its_card_shows | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: 모델 이름을 입력받지 않음 |
| 189 | CommandTest.test_a_hidden_name_no_card_has_can_still_be_shown | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: 모델 이름별 숨김이 없음 |
| 199 | CommandTest.test_toggle_without_a_model_changes_nothing | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: 폴러의 toggle 하위 명령이 없음 |
| 205 | CommandTest.test_no_arguments_polls | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: 폴러 명령줄이 없음 |
| 235 | ScriptTest.test_the_script_hides_and_the_next_run_shows_again | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: toggle.sh 가 없음 |
| 246 | ScriptTest.test_the_script_without_a_model_changes_nothing | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: toggle.sh 가 없음 |
| 253 | ScriptTest.test_the_script_refuses_a_misspelled_model | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: toggle.sh 가 없음 |
| 260 | ScriptTest.test_the_script_is_executable | 안 옮김 | 없음 | 새 앱에 해당 기능 없음: toggle.sh 가 없음 |

## test_menubar.py

| 줄 | Python 시험 | 결과 | Swift 시험 (파일:줄) | 비고 |
|---|---|---|---|---|
| 53 | HeadlineTest.test_the_menu_bar_names_the_account_and_the_tightest_window_left | 안 옮김 | 참고: `MultiAccountTests.swift:41` MultiAccountTests.everyAccountShowsItsLogoBadgeAndWeeklyShareLeftInTheFirstOrder<br>`PanelModelTests.swift:231` PanelModelTests.theMenuBarItemNamesEveryShownAccountAndItsWeeklyShareLeft | 규칙 바뀜: 메뉴바는 로고·배지와 주간 남은 %만(4.7). 이름은 접근성 이름에 |
| 58 | HeadlineTest.test_a_model_scoped_window_never_sets_the_menu_bar_number | 옮김 | `OldPollerCaseTests.swift:103` OldPollerCaseTests.aModelScopedWindowNeverSetsTheMenuBarNumber | 같은 입력(Session 18·Weekly 39·Fable 95). 규칙 바뀜: 메뉴바에 계정 이름 없이 주간 남은 %만(4.7) |
| 64 | HeadlineTest.test_a_reading_with_only_a_model_scoped_window_still_has_a_number | 안 옮김 | 참고: `MenuBarModelTests.swift:40` MenuBarModelTests.anAccountWithNoWeeklyWindowShowsADash | 규칙 바뀜: 주간 창이 없으면 "–"(4.7) |
| 69 | HeadlineTest.test_a_window_whose_reset_has_passed_reads_as_fully_left | 옮김 | `ReadingLifecycleTests.swift:175` ReadingLifecycleTests.aWindowWhoseResetHasPassedShowsAllOfItLeft<br>`PanelModelTests.swift:123` PanelModelTests.aWindowWhoseResetHasPassedReadsFullyLeftWithNoReset |  |
| 74 | HeadlineTest.test_the_provider_symbol_rides_on_every_menu_bar_line | 옮김 | `MultiAccountTests.swift:41` MultiAccountTests.everyAccountShowsItsLogoBadgeAndWeeklyShareLeftInTheFirstOrder | 기호 대신 서비스 로고 |
| 81 | HeadlineTest.test_little_left_turns_the_number_orange_then_red | 옮김 | `MenuBarModelTests.swift:31` MenuBarModelTests.theShareLeftPicksOneOfFourColours | 규칙 바뀜: 50·25·10 경계 네 단계(4.7) |
| 92 | StalenessTest.test_a_fresh_reading_is_a_measurement | 옮김 | `MenuBarModelTests.swift:62` MenuBarModelTests.aReadingFourteenMinutesOldKeepsItsColour<br>`PanelModelTests.swift:98` PanelModelTests.aFreshReadingTakesTheColourStepOfItsShareLeft<br>`PanelModelTests.swift:190` PanelModelTests.theFooterSaysHowLongAgoTheLastRefreshFinished | 규칙 바뀜: "N분 전 측정" 줄 대신 바닥 줄 갱신 시각 |
| 99 | StalenessTest.test_an_old_reading_is_marked_as_an_estimate | 옮김 | `MenuBarModelTests.swift:47` MenuBarModelTests.aReadingSixteenMinutesOldIsGreyWithATilde<br>`PanelModelTests.swift:89` PanelModelTests.aStaleReadingIsGreyWithATildeOnEveryRow<br>`PanelModelTests.swift:225` PanelModelTests.aStaleRowSaysHowOldItsValueIs |  |
| 108 | DropdownTest.test_every_window_is_listed_with_its_reset | 옮김 | `PanelModelTests.swift:108` PanelModelTests.theOldDropdownsWindowListBecomesRowsWithTheirResets<br>`PanelModelTests.swift:69` PanelModelTests.windowRowsRunSessionWeeklyModelScopedThenLengthWindows | 규칙 바뀜: "2시간 후", 요일·시각 "금 09:00" |
| 118 | DropdownTest.test_english_labels | 안 옮김 | 없음 | 영어 UI는 범위 밖(11장) |
| 124 | DropdownTest.test_a_hidden_model_is_left_out | 안 옮김 | 참고: `PanelDisplayTests.swift:57` PanelDisplayTests.theModelLimitsSwitchTakesModelScopedWindowsOutOfEveryAccount | 모델 이름별 숨김이 없음. 표시 토글이 모델별 창 전부를 가림(4.8) |
| 130 | DropdownTest.test_text_that_would_break_swiftbar_lines_is_defused | 옮김 | `PanelModelTests.swift:134` PanelModelTests.aPlanNameReachesItsChipUnchanged | SwiftBar 줄 문법이 없어 글자를 바꾸지 않고 그대로 보임 |
| 137 | DropdownTest.test_poll_now_kicks_the_installed_agent | 옮김 | `PanelModelTests.swift:342` PanelModelTests.FromTheEngine.pressingRefreshAgainWhileOneRunsAddsNoRequestAndTheFooterKeepsSpinning | launchd kickstart 대신 새로 고침 버튼·⌘R |
| 145 | DropdownTest.test_an_account_with_no_reading_yet_says_so | 옮김 | `PanelModelTests.swift:326` PanelModelTests.FromTheEngine.beforeTheFirstReadingEveryBlockSaysItIsLoading<br>`MultiAccountTests.swift:82` MultiAccountTests.beforeTheFirstReadingEveryAccountShowsADash |  |
| 172 | PluginTest.test_one_plugin_per_account_whose_home_exists | 안 옮김 | 없음 | SwiftBar 플러그인이 없음 |
| 181 | PluginTest.test_a_plugin_runs_the_entry_point_for_its_account | 안 옮김 | 없음 | SwiftBar 플러그인이 없음 |
| 191 | PluginTest.test_a_plugin_for_an_account_no_longer_polled_is_removed_and_nothing_else | 안 옮김 | 없음 | SwiftBar 플러그인이 없음 |
| 203 | PluginTest.test_plugins_run_on_the_interpreter_the_agent_runs | 안 옮김 | 없음 | SwiftBar 플러그인·Python 해석기가 없음 |
| 213 | PluginTest.test_update_does_nothing_until_the_folder_was_set_up | 안 옮김 | 없음 | SwiftBar 플러그인 폴더가 없음 |
| 229 | MenubarCommandTest.test_it_draws_the_named_accounts_stored_reading | 옮김 | `ReadingLifecycleTests.swift:52` ReadingLifecycleTests.theLastReadingIsShownAgainRightAfterARestart<br>`CodexUsageTests.swift:228` CodexUsageTests.eachHomeIsReadWithItsOwnLoginAndKeepsItsOwnReading |  |
| 238 | MenubarCommandTest.test_a_reading_from_the_other_provider_is_not_drawn | 옮김 | `OldPollerCaseTests.swift:119` OldPollerCaseTests.aStoredReadingOfTheOtherProviderIsNotDrawn |  |
| 246 | MenubarCommandTest.test_an_account_the_agent_does_not_poll_still_draws_something | 안 옮김 | 없음 | SwiftBar 플러그인 명령이 없음. 앱이 찾은 계정만 그림 |

## test_stale_reading.py

| 줄 | Python 시험 | 결과 | Swift 시험 (파일:줄) | 비고 |
|---|---|---|---|---|
| 116 | PersistenceTest.test_a_reading_survives_a_round_trip | 옮김 | `ReadingLifecycleTests.swift:52` ReadingLifecycleTests.theLastReadingIsShownAgainRightAfterARestart |  |
| 129 | PersistenceTest.test_a_reading_is_persisted_by_identity_never_by_label | 안 옮김 | 없음 | 저장하는 읽기에 표시 문구 칸이 없어 지킬 대상이 없음(창 id만 저장) |
| 138 | PersistenceTest.test_the_obsolete_reset_state_file_reads_as_absent | 옮김 | `ReadingLifecycleTests.swift:76` ReadingLifecycleTests.aStoredFileThatIsNotAReadingReadsAsNoReading | 옛 꼴 {"현재 세션": …} 인자 |
| 143 | PersistenceTest.test_something_that_is_not_a_reading_reads_as_absent | 옮김 | `ReadingLifecycleTests.swift:76` ReadingLifecycleTests.aStoredFileThatIsNotAReadingReadsAsNoReading | {}, [], 다른 모양 인자 |
| 161 | PersistenceTest.test_a_state_file_we_cannot_read_at_all_is_absent_rather_than_fatal | 옮김 | `ReadingLifecycleTests.swift:76` ReadingLifecycleTests.aStoredFileThatIsNotAReadingReadsAsNoReading | "not text \u{FF}" 인자, 뒤이은 갱신이 정상 |
| 173 | PersistenceTest.test_a_window_without_a_usable_share_is_left_out_on_the_way_back_in | 안 옮김 | 참고: `ReadingLifecycleTests.swift:76` ReadingLifecycleTests.aStoredFileThatIsNotAReadingReadsAsNoReading | 동작이 다름: 저장 파일을 Codable로 엄격히 읽어, 깨진 칸이 있으면 그 계정의 저장 읽기 전체를 버림(티켓 01 결정). 창 하나만 빼는 동작은 없음 |
| 182 | PersistenceTest.test_a_persisted_reset_is_not_put_back_through_the_plausibility_window | 옮김 | `ReadingLifecycleTests.swift:87` ReadingLifecycleTests.aStoredResetIsNotPutBackThroughThePlausibilityRange |  |
| 197 | DecayTest.test_a_window_whose_reset_has_passed_reads_zero_and_loses_its_countdown | 옮김 | `ReadingLifecycleTests.swift:175` ReadingLifecycleTests.aWindowWhoseResetHasPassedShowsAllOfItLeft |  |
| 205 | DecayTest.test_a_window_that_has_not_reset_yet_is_untouched | 옮김 | `ReadingLifecycleTests.swift:183` ReadingLifecycleTests.aWindowWhoseResetIsStillAheadIsUntouched |  |
| 212 | DecayTest.test_a_window_with_no_reset_is_untouched | 옮김 | `ReadingLifecycleTests.swift:191` ReadingLifecycleTests.aWindowWithNoResetIsUntouched |  |
| 217 | DecayTest.test_decaying_an_already_decayed_reading_changes_nothing | 옮김 | `ReadingLifecycleTests.swift:208` ReadingLifecycleTests.decayingTwiceChangesNothingMoreAndKeepsIdentities |  |
| 226 | DecayTest.test_a_reset_that_had_already_passed_when_the_reading_was_captured_is_left_alone | 옮김 | `ReadingLifecycleTests.swift:200` ReadingLifecycleTests.aResetAlreadyPastWhenCapturedIsLeftAlone |  |
| 236 | DecayTest.test_the_labels_and_identities_survive_decay | 옮김 | `ReadingLifecycleTests.swift:208` ReadingLifecycleTests.decayingTwiceChangesNothingMoreAndKeepsIdentities |  |
| 251 | CarryForwardTest.test_a_reset_that_fails_validation_keeps_the_one_already_persisted | 옮김 | `ReadingLifecycleTests.swift:130` ReadingLifecycleTests.aResetThatFailsValidationKeepsTheOneAlreadyStored |  |
| 260 | CarryForwardTest.test_an_outage_that_runs_past_the_carried_reset_still_decays_the_window | 옮김 | `ReadingLifecycleTests.swift:139` ReadingLifecycleTests.anOutageRunningPastTheCarriedResetStillDecaysTheWindow |  |
| 270 | CarryForwardTest.test_a_carried_reset_that_has_already_passed_is_not_carried | 옮김 | `ReadingLifecycleTests.swift:149` ReadingLifecycleTests.aCarriedResetThatHasAlreadyPassedIsNotCarried |  |
| 279 | CarryForwardTest.test_used_shares_always_come_from_the_new_response | 옮김 | `ReadingLifecycleTests.swift:158` ReadingLifecycleTests.usedSharesAlwaysComeFromTheNewAnswer |  |
| 287 | CarryForwardTest.test_a_window_with_no_reset_from_either_source_simply_has_none | 옮김 | `ReadingLifecycleTests.swift:167` ReadingLifecycleTests.aWindowWithNoResetFromEitherSourceHasNone |  |
| 303 | LegacyShapeTest.test_the_card_keeps_working_when_the_primary_shape_disappears | 옮김 | `ClaudeResponseTests.swift:191` ClaudeResponseTests.theOlderFieldsProduceTheSessionAndWeeklyWindowsTheLimitsWould |  |
| 313 | LegacyShapeTest.test_a_share_that_contradicts_the_scale_leaves_the_previous_reading_standing | 옮김 | `ClaudeResponseTests.swift:203` ClaudeResponseTests.aLegacyShareOutsideTheScaleKeepsThePreviousReading |  |
| 327 | RecoveryTest.test_a_successful_poll_persists_the_reading_beside_the_card | 옮김 | `ReadingLifecycleTests.swift:52` ReadingLifecycleTests.theLastReadingIsShownAgainRightAfterARestart | 규칙 바뀜: 카드 옆이 아니라 앱 상태 폴더(4.12) |
| 334 | RecoveryTest.test_recovery_rebuilds_the_card_with_the_spacing_between_windows_intact | 안 옮김 | 참고: `ReadingLifecycleTests.swift:139` ReadingLifecycleTests.anOutageRunningPastTheCarriedResetStillDecaysTheWindow | RunCat 카드 간격이 없음. 복원 값 자체는 따로 시험됨 |
| 352 | RecoveryTest.test_the_spacing_survives_however_many_failed_polls_follow | 안 옮김 | 없음 | RunCat 카드 간격이 없음 |
| 363 | RecoveryTest.test_recovery_still_works_after_the_interface_language_changes | 안 옮김 | 없음 | 영어 UI·언어 전환이 없음(11장) |
| 375 | RecoveryTest.test_recovery_keeps_counting_down_the_windows_that_have_not_reset | 옮김 | `ReadingLifecycleTests.swift:183` ReadingLifecycleTests.aWindowWhoseResetIsStillAheadIsUntouched<br>`PanelModelTests.swift:43` PanelModelTests.aSessionWindowShowsTheTimeLeftUntilItsReset |  |
| 382 | RecoveryTest.test_an_expired_token_recovers_the_same_way_an_unreachable_endpoint_does | 옮김 | `ReadingLifecycleTests.swift:117` ReadingLifecycleTests.anExpiredTokenKeepsTheReadingTheSameWayAnUnreachableEndpointDoes |  |
| 389 | RecoveryTest.test_recovery_without_a_reading_leaves_the_published_card_alone | 옮김 | `ReadingLifecycleTests.swift:63` ReadingLifecycleTests.beforeAnyReadingTheMenuBarShowsADash<br>`MenuBarModelTests.swift:158` AccountHealthTests.anExpiredLoginWithNoReadingAtAllIsLoginExpired |  |
| 399 | RecoveryTest.test_a_failed_poll_never_rewrites_the_reading | 옮김 | `ReadingLifecycleTests.swift:97` ReadingLifecycleTests.aFailedRefreshNeverRewritesTheStoredReading |  |

## test_usage_reading.py

| 줄 | Python 시험 | 결과 | Swift 시험 (파일:줄) | 비고 |
|---|---|---|---|---|
| 92 | ClaudeReadingTest.test_windows_carry_stable_identities | 옮김 | `ClaudeResponseTests.swift:68` ClaudeResponseTests.windowsCarryStableIdentitiesInResponseOrder |  |
| 97 | ClaudeReadingTest.test_no_identity_contains_a_display_label | 안 옮김 | 없음 | 표시 문자열 묶음(ko/en)이 없어짐(UI 한국어만, 11장) |
| 104 | ClaudeReadingTest.test_a_model_scoped_window_carries_the_model_name_as_its_label | 옮김 | `ClaudeUsageTests.swift:19` ClaudeUsageTests.theSampleHasAFableWindowFullyLeftNoSessionWindowAndTheMax20xPlan | label "Fable" |
| 110 | ClaudeReadingTest.test_used_shares_and_resets_survive_the_mapping | 옮김 | `ClaudeResponseTests.swift:72` ClaudeResponseTests.usedSharesAndResetsSurviveTheMapping |  |
| 118 | ClaudeReadingTest.test_the_reading_records_the_provider_plan_and_moment | 옮김 | `ClaudeUsageTests.swift:19` ClaudeUsageTests.theSampleHasAFableWindowFullyLeftNoSessionWindowAndTheMax20xPlan<br>`ReadingLifecycleTests.swift:52` ReadingLifecycleTests.theLastReadingIsShownAgainRightAfterARestart | 플랜과 capturedAt |
| 125 | ClaudeReadingTest.test_a_window_with_no_numeric_share_is_left_out | 옮김 | `ClaudeResponseTests.swift:79` ClaudeResponseTests.aWindowWithNoNumericShareIsLeftOut |  |
| 133 | ClaudeReadingTest.test_an_unknown_kind_is_ignored_rather_than_guessed_at | 옮김 | `ClaudeResponseTests.swift:84` ClaudeResponseTests.anUnknownKindIsIgnored |  |
| 141 | ClaudeReadingTest.test_a_scoped_window_without_a_model_name_has_no_identity_to_use | 옮김 | `ClaudeResponseTests.swift:89` ClaudeResponseTests.aScopedWindowWithoutAModelNameIsDropped |  |
| 151 | ClaudeReadingTest.test_two_scoped_windows_stay_apart | 옮김 | `ClaudeResponseTests.swift:94` ClaudeResponseTests.twoScopedWindowsStayApart |  |
| 162 | ClaudeReadingTest.test_a_response_with_no_limits_maps_to_no_windows | 옮김 | `ClaudeResponseTests.swift:107` ClaudeResponseTests.anAnswerWithNoWindowsLeavesThePreviousReadingStanding | 규칙 바뀜: 창이 없는 응답은 해석 실패로 보고 이전 읽기 유지(4.14) |
| 169 | BoundaryValidationTest.test_a_used_share_above_100_is_clamped_and_said_out_loud | 옮김 | `ClaudeResponseTests.swift:128` ClaudeResponseTests.aShareAbove100IsClampedTo100AndLogged |  |
| 175 | BoundaryValidationTest.test_a_negative_used_share_is_clamped_and_said_out_loud | 옮김 | `ClaudeResponseTests.swift:135` ClaudeResponseTests.aNegativeShareIsClampedToZeroAndLogged |  |
| 181 | BoundaryValidationTest.test_a_share_inside_the_range_passes_silently | 옮김 | `ClaudeResponseTests.swift:142` ClaudeResponseTests.aShareInsideTheRangePassesSilently |  |
| 187 | BoundaryValidationTest.test_a_reset_in_milliseconds_is_discarded | 옮김 | `ClaudeResponseTests.swift:166` ClaudeResponseTests.anImplausibleResetIsDiscardedButTheWindowStays | 인자 "3026-…" |
| 191 | BoundaryValidationTest.test_a_relative_reset_is_discarded | 옮김 | `ClaudeResponseTests.swift:166` ClaudeResponseTests.anImplausibleResetIsDiscardedButTheWindowStays | 인자 "1970-01-01T05:00:00Z" |
| 195 | BoundaryValidationTest.test_a_reset_that_is_not_a_number_is_discarded | 옮김 | `ClaudeResponseTests.swift:182` ClaudeResponseTests.aResetThatIsNotAStringLeavesTheWindowWithoutACountdown<br>`ClaudeResponseTests.swift:174` ClaudeResponseTests.anUnreadableResetLeavesTheWindowWithoutACountdown |  |
| 200 | BoundaryValidationTest.test_a_plausible_reset_is_kept | 옮김 | `ClaudeResponseTests.swift:154` ClaudeResponseTests.aPlausibleResetIsKept | −1시간, +29일 인자 |
| 205 | BoundaryValidationTest.test_a_reset_claude_cannot_state_leaves_the_window_without_a_countdown | 옮김 | `ClaudeResponseTests.swift:166` ClaudeResponseTests.anImplausibleResetIsDiscardedButTheWindowStays<br>`ClaudeResponseTests.swift:174` ClaudeResponseTests.anUnreadableResetLeavesTheWindowWithoutACountdown<br>`ClaudeResponseTests.swift:182` ClaudeResponseTests.aResetThatIsNotAStringLeavesTheWindowWithoutACountdown |  |
| 218 | BoundaryValidationTest.test_an_unreadable_reset_leaves_the_window_but_drops_its_countdown | 옮김 | `ClaudeResponseTests.swift:174` ClaudeResponseTests.anUnreadableResetLeavesTheWindowWithoutACountdown |  |
| 225 | BoundaryValidationTest.test_an_implausible_reset_leaves_the_window_but_drops_its_countdown | 옮김 | `ClaudeResponseTests.swift:166` ClaudeResponseTests.anImplausibleResetIsDiscardedButTheWindowStays |  |
| 232 | BoundaryValidationTest.test_a_window_with_no_countdown_renders_as_a_single_row | 옮김 | `PanelModelTests.swift:62` PanelModelTests.aWindowWithNoKnownResetLeavesTheResetBlank | 카드 두 줄 대신 패널 한 줄의 재설정 칸이 빔 |
| 251 | LegacyResponseTest.test_the_older_fields_produce_the_reading_the_primary_shape_would_have | 옮김 | `ClaudeResponseTests.swift:191` ClaudeResponseTests.theOlderFieldsProduceTheSessionAndWeeklyWindowsTheLimitsWould |  |
| 256 | LegacyResponseTest.test_the_older_fields_are_read_only_when_the_primary_shape_is_absent | 옮김 | `ClaudeResponseTests.swift:198` ClaudeResponseTests.theOlderFieldsAreReadOnlyWhenLimitsIsAbsent |  |
| 264 | LegacyResponseTest.test_a_share_that_cannot_be_a_percentage_publishes_nothing | 옮김 | `ClaudeResponseTests.swift:203` ClaudeResponseTests.aLegacyShareOutsideTheScaleKeepsThePreviousReading | 120·140·−3 인자 |
| 276 | LegacyResponseTest.test_the_scale_it_could_not_reconcile_is_named_out_loud | 옮김 | `ClaudeResponseTests.swift:212` ClaudeResponseTests.theFieldThatBrokeTheScaleIsNamedInTheLog |  |
| 284 | LegacyResponseTest.test_the_ends_of_the_scale_are_readings_like_any_other | 옮김 | `ClaudeResponseTests.swift:220` ClaudeResponseTests.theEndsOfTheScaleAreReadings | 0·100 인자 |
| 296 | LegacyResponseTest.test_a_share_of_zero_point_seven_five_is_read_as_a_percentage | 옮김 | `ClaudeResponseTests.swift:228` ClaudeResponseTests.aFractionalUtilizationIsReadAsAPercentage |  |
| 304 | LegacyResponseTest.test_a_window_the_older_fields_do_not_carry_is_simply_absent | 옮김 | `ClaudeResponseTests.swift:235` ClaudeResponseTests.aWindowTheOlderFieldsDoNotCarryIsAbsent |  |
| 310 | LegacyResponseTest.test_a_share_that_is_not_a_number_leaves_that_window_out | 옮김 | `ClaudeResponseTests.swift:239` ClaudeResponseTests.aLegacyShareThatIsNotANumberLeavesThatWindowOut |  |
| 315 | LegacyResponseTest.test_the_older_fields_carry_the_same_reset_validation | 옮김 | `ClaudeResponseTests.swift:243` ClaudeResponseTests.theOlderFieldsCarryTheSameResetValidation |  |
| 327 | ClaudeCardTest.test_renders_exactly_the_card_the_poller_wrote | 안 옮김 | 없음 | RunCat 카드 서식이 새 앱에 없음 |
| 330 | ClaudeCardTest.test_renders_the_same_windows_in_english | 안 옮김 | 없음 | 영어 UI는 범위 밖(11장) |
| 341 | ClaudeCardTest.test_the_language_moves_the_labels_and_nothing_else | 안 옮김 | 없음 | 영어 UI·언어 전환이 없음(11장) |
| 350 | ClaudeCardTest.test_a_window_past_its_reset_shows_no_countdown | 옮김 | `ReadingLifecycleTests.swift:208` ReadingLifecycleTests.decayingTwiceChangesNothingMoreAndKeepsIdentities<br>`PanelModelTests.swift:123` PanelModelTests.aWindowWhoseResetHasPassedReadsFullyLeftWithNoReset |  |
| 361 | ClaudeCardTest.test_every_block_is_followed_by_one_blank_line | 안 옮김 | 없음 | RunCat 카드 서식이 새 앱에 없음 |
| 371 | ClaudeCardTest.test_a_blank_line_never_lands_between_a_rows_text_and_its_bar | 안 옮김 | 없음 | RunCat 카드 서식이 새 앱에 없음 |
| 389 | ClaudeCardTest.test_the_menu_bar_carries_the_session_and_weekly_windows | 옮김 | `ClaudeUsageTests.swift:6` ClaudeUsageTests.theMeasuredSampleShowsSixtyNinePercentLeftThisWeekInGreen | 규칙 바뀜: 메뉴바는 주간만(4.7) |
| 392 | ClaudeCardTest.test_the_card_shows_what_is_left_while_the_reading_keeps_what_was_used | 옮김 | `MenuBarModelTests.swift:36` MenuBarModelTests.theShareLeftIsRoundedDown<br>`ClaudeResponseTests.swift:72` ClaudeResponseTests.usedSharesAndResetsSurviveTheMapping |  |
| 404 | ClaudeCardTest.test_a_fractional_share_left_carries_no_float_noise | 옮김 | `MenuBarModelTests.swift:36` MenuBarModelTests.theShareLeftIsRoundedDown | 규칙 바뀜: 내림 정수(12.7 사용 → "87%") |
| 409 | ClaudeCardTest.test_without_session_or_weekly_the_menu_bar_shows_the_window_with_the_least_left | 옮김 | `MenuBarModelTests.swift:40` MenuBarModelTests.anAccountWithNoWeeklyWindowShowsADash | 규칙 바뀜: 주간 창이 없으면 "–"(4.7) |
| 420 | ClaudeCardTest.test_the_clock_that_is_handed_in_is_the_one_that_is_used | 옮김 | `MenuBarModelTests.swift:47` MenuBarModelTests.aReadingSixteenMinutesOldIsGreyWithATilde<br>`PanelModelTests.swift:43` PanelModelTests.aSessionWindowShowsTheTimeLeftUntilItsReset | 모든 시험이 고정 시계를 주입 |
| 428 | ClaudeCardTest.test_a_reading_with_no_windows_renders_nothing_to_publish | 옮김 | `ClaudeResponseTests.swift:107` ClaudeResponseTests.anAnswerWithNoWindowsLeavesThePreviousReadingStanding |  |
| 432 | ClaudeCardTest.test_a_window_that_renders_nothing_leaves_no_stray_spacing | 안 옮김 | 없음 | RunCat 카드 서식이 새 앱에 없음 |
| 449 | InterfaceLanguageTest.test_loading_the_module_never_shells_out | 안 옮김 | 없음 | 언어 감지가 없음(UI 한국어만, 11장) |
| 467 | InterfaceLanguageTest.test_the_language_is_resolved_when_a_label_set_is_asked_for | 안 옮김 | 없음 | 언어 감지가 없음(11장) |
| 475 | InterfaceLanguageTest.test_the_language_is_determined_once_however_many_cards_are_rendered | 안 옮김 | 없음 | 언어 감지가 없음(11장) |
| 486 | InterfaceLanguageTest.test_an_explicit_language_needs_no_detection | 안 옮김 | 없음 | 언어 설정 RUNCAT_LANG 이 없음(11장) |
| 492 | InterfaceLanguageTest.test_every_language_carries_the_same_display_strings | 안 옮김 | 없음 | 표시 문자열 묶음(ko/en)이 없음(11장) |
| 502 | AccountRowTest.test_another_home_names_itself_and_its_plan | 안 옮김 | 참고: `PanelModelTests.swift:301` PanelModelTests.FromTheEngine.everyAccountHasAHeadOfNameEmailAndPlanInTheUsersOrder | RunCat 카드 계정 줄이 없음. 패널 머리가 이름·이메일·플랜 칩을 보임 |
| 506 | AccountRowTest.test_the_default_home_shows_its_plan | 안 옮김 | 참고: `PanelModelTests.swift:301` PanelModelTests.FromTheEngine.everyAccountHasAHeadOfNameEmailAndPlanInTheUsersOrder | RunCat 카드 계정 줄이 없음 |
| 510 | AccountRowTest.test_another_home_with_no_known_plan_still_names_itself | 안 옮김 | 참고: `PanelModelTests.swift:301` PanelModelTests.FromTheEngine.everyAccountHasAHeadOfNameEmailAndPlanInTheUsersOrder | RunCat 카드 계정 줄이 없음 |
| 514 | AccountRowTest.test_with_nothing_to_say_there_is_no_row | 안 옮김 | 없음 | RunCat 카드 계정 줄이 없음 |
| 517 | AccountRowTest.test_the_title_is_the_provider_name_alone | 안 옮김 | 없음 | RunCat 카드 제목이 없음 |
| 524 | ClaudePlanLabelTest.test_a_tier_that_names_the_plan_is_shown | 옮김 | `ClaudeResponseTests.swift:260` ClaudeResponseTests.thePlanComesFromTheTierElseTheSubscription |  |
| 528 | ClaudePlanLabelTest.test_the_generic_tier_falls_back_to_the_subscription | 옮김 | `ClaudeResponseTests.swift:260` ClaudeResponseTests.thePlanComesFromTheTierElseTheSubscription |  |
| 534 | ClaudePlanLabelTest.test_the_generic_tier_alone_shows_no_plan | 옮김 | `ClaudeResponseTests.swift:260` ClaudeResponseTests.thePlanComesFromTheTierElseTheSubscription |  |
