#!/usr/bin/env bash
# Keep actionable Xcode failures and XCTest results visible in the GitHub check.
set -euo pipefail
log=$(mktemp)
trap 'rm -f "$log"' EXIT
if ! xcodebuild -project "IPA GaN.xcodeproj" -scheme "IPA GaN" "$@" 2>&1 | tee "$log"; then
  matches=$(grep -Ei 'error:|undefined symbols|library not found|failed to resolve|could not resolve|test case .* failed \(|failed to launch|fatal error|>>> (Unknown issuer|Build .*failed|Failed to)' "$log" | head -n 14 || true)
  if [[ -z "$matches" ]]; then
    matches=$(grep -E '[^[:space:]]' "$log" | tail -n 10 || true)
  fi
  while IFS= read -r line; do
    [[ -n "$line" ]] && printf '::error::%s\n' "${line//%/%25}"
  done <<< "$matches"
  exit 1
fi
if [[ "${!#}" == test-without-building ]]; then
  grep -E 'Test Case .*testHomeTabsAndAbout.* passed' "$log" >/dev/null || {
    echo "::error::Missing dark mode navigation test"
    exit 1
  }
fi
if [[ "${!#}" == test ]]; then
  for case_name in testAppIdentityAndBrandAsset testCertificateExpansionAtExpiry testCertificateRenewalAndUnknownExpiry \
    testBookmarkPersistence testLegacy220Bookmarks testSavePresetToPersonalBookmarksAfter221Upgrade \
    testBookmarkFailurePreservesSavedData testBrowserHistoryVisitsAndSearch testBrowserHistoryLimitsAndClearing \
    testDelayedHistoryTitle testBrowserDownloadResponseAndCancellationRules testIPAReadsMetadataAndOneIcon testMetadataReadOnLargeArchive \
    testArchivedApplicationLayout testEmbeddedBundleIsNotSelectedAsMainApplication testSingleEntryExtraction \
    testDamagedZIPRejectedDuringExtraction testZIPContainingIPA testImportRollback \
    testUnindexed218PackagesOnly testManifestUsesArchiveIdentityAndServedPackageRoute testDownloadContentAndRecovery \
    testShareDeliveryAcrossContainers testProvisioningDiagnostics testFailedInstallClearsProgress \
    testRestoreSigningChoice testCredentialFailuresAndRetryPolicy testCertificateZIPImport \
    testDeviceIPASigningWithExtensions testLocalInstallMode testRetryAfterUnclaimedLocalManifest \
    testInstallSessionRoutes testTransferRetryReleasesServer testHTTPErrorDoesNotTriggerImport \
    testInstallTransfer testInstallAudioMixing testLoopbackHTTPS \
    testDNSRegistrationDeadline testLocalProfileStatus testIndependentDNS testMixed214And218Data testCompletedDownloadSurvivesContainerChange \
    testRepeatedSigningKeepsStableNames testDownloadProgressIsRowLocal testPipelineProgressIsOverlayLocal testHomeTabsAndAbout testManualBookmarkFromPlus \
    testSaveBuiltInBookmarkAndRelaunch testShortcutsBookmarksAndSigningPreferences; do
    grep -E "Test Case .*${case_name}.* passed" "$log" >/dev/null || {
      echo "::error::Missing successful regression test $case_name"
      exit 1
    }
  done
  grep -E 'Executed [0-9]+ tests|32 MiB fixture' "$log" | tail -n 6 | while IFS= read -r line; do
    printf '::notice::%s\n' "${line//%/%25}"
  done || true
fi
