import XCTest
@testable import WireDogMessenger

/// No suggested name, alone or in combination, and no handle code, may be offensive. Every one of the 3,600 pairs of
/// the suggested names is joined and checked against a list of profanity, sexual words, slurs and violent words, both inside a
/// word and across the join ("Glass" + "Ear" must not make a word the two never were).
///
/// The first part of the list is "List of Dirty, Naughty, Obscene, and Otherwise Bad Words" (an open-source list of English
/// words, Creative Commons Attribution 4.0, see ACKNOWLEDGMENTS.md), written without spaces. The rest are slurs and hateful
/// or violent words it lacks. A word added to the name lists that matches fails here, and so does a new entry in this list
/// that matches an existing name.
final class NameSafetyTests: XCTestCase {
    /// Stored as base64 so the words are not readable, or found by search, in the source.
    private static let encodedBlocklist = """
        MmcxYywyZ2lybHMxY3VwLGFjcm90b21vcGhpbGlhLGFsYWJhbWFob3Rwb2NrZXQsYWxhc2thbnBpcGVsaW5lLGFuYWwsYW5pbGlu\
        Z3VzLGFudXMsYXBlc2hpdCxhcnNlaG9sZSxhc3MsYXNzaG9sZSxhc3NtdW5jaCxhdXRvZXJvdGljLGJhYmVsYW5kLGJhYnliYXR0\
        ZXIsYmFieWp1aWNlLGJhbGxnYWcsYmFsbGdyYXZ5LGJhbGxraWNraW5nLGJhbGxsaWNraW5nLGJhbGxzYWNrLGJhbGxzdWNraW5n\
        LGJhbmdicm9zLGJhbmdidXMsYmFyZWJhY2ssYmFyZWx5bGVnYWwsYmFyZW5ha2VkLGJhc3RhcmQsYmFzdGFyZG8sYmFzdGluYWRv\
        LGJidyxiZHNtLGJlYW5lcixiZWFuZXJzLGJlYXN0aWFsaXR5LGJlYXZlcmNsZWF2ZXIsYmVhdmVybGlwcyxiZXN0aWFsaXR5LGJp\
        Z2JsYWNrLGJpZ2JyZWFzdHMsYmlna25vY2tlcnMsYmlndGl0cyxiaW1ib3MsYmlyZGxvY2ssYml0Y2gsYml0Y2hlcyxibGFja2Nv\
        Y2ssYmxvbmRlYWN0aW9uLGJsb25kZW9uYmxvbmRlYWN0aW9uLGJsb3dqb2IsYmxvd3lvdXJsb2FkLGJsdWV3YWZmbGUsYmx1bXBr\
        aW4sYm9sbG9ja3MsYm9tYixib25kYWdlLGJvbmVyLGJvb2IsYm9vYnMsYm9vZ2VyLGJvb3R5Y2FsbCxicm93bnNob3dlcnMsYnJ1\
        bmV0dGVhY3Rpb24sYnVra2FrZSxidWxsZHlrZSxidWxsZXR2aWJlLGJ1bGxzaGl0LGJ1bmdob2xlLGJ1c3R5LGJ1dHQsYnV0dGNo\
        ZWVrcyxidXR0aG9sZSxjYW1lbHRvZSxjYW1naXJsLGNhbXNsdXQsY2Ftd2hvcmUsY2FycGV0bXVuY2hlcixjaGluayxjaG9jb2xh\
        dGVyb3NlYnVkcyxjaG9rZSxjaWFsaXMsY2lyY2xlamVyayxjbGV2ZWxhbmRzdGVhbWVyLGNsaXQsY2xpdG9yaXMsY2xvdmVyY2xh\
        bXBzLGNsdXN0ZXJmdWNrLGNvY2FpbmUsY29jayxjb2Nrcyxjb29uLGNvb25zLGNvcHJvbGFnbmlhLGNvcHJvcGhpbGlhLGNvcm5o\
        b2xlLGNvcnBzZSxjcmFjayxjcmVhbXBpZSxjcmVlcCxjcmlwcGxlLGN1bSxjdW1taW5nLGN1bXNob3QsY3Vtc2hvdHMsY3Vubmls\
        aW5ndXMsY3VudCxkYXJraWUsZGF0ZXJhcGUsZGVhZCxkZWVwdGhyb2F0LGRlbmRyb3BoaWxpYSxkaWNrLGRpZSxkaWxkbyxkaW5n\
        bGViZXJyaWVzLGRpbmdsZWJlcnJ5LGRpcnR5cGlsbG93cyxkaXJ0eXNhbmNoZXosZG9nZ2llc3R5bGUsZG9nZ3lzdHlsZSxkb2dz\
        dHlsZSxkb2xjZXR0LGRvbWluYXRpb24sZG9taW5hdHJpeCxkb21tZXMsZG9ua2V5cHVuY2gsZG91YmxlZG9uZyxkb3VibGVwZW5l\
        dHJhdGlvbixkcGFjdGlvbixkcnVnLGRyeWh1bXAsZHVtYixkdmRhLGVhdG15YXNzLGVjY2hpLGVqYWN1bGF0aW9uLGVyb3RpYyxl\
        cm90aXNtLGVzY29ydCxldW51Y2gsZmFnLGZhZ2dvdCxmYXJ0LGZhdCxmZWNhbCxmZWxjaCxmZWxsYXRpbyxmZWx0Y2gsZmVtYWxl\
        c3F1aXJ0aW5nLGZlbWRvbSxmaWdnaW5nLGZpbmdlcmJhbmcsZmluZ2VyaW5nLGZpc3RpbmcsZm9vdGZldGlzaCxmb290am9iLGZy\
        b3R0aW5nLGZ1Y2ssZnVja2J1dHRvbnMsZnVja2luLGZ1Y2tpbmcsZnVja3RhcmRzLGZ1ZGdlcGFja2VyLGZ1dGFuYXJpLGdhbmdi\
        YW5nLGdhcyxnYXlzZXgsZ2VuaXRhbHMsZ2Vub2NpZGUsZ2lhbnRjb2NrLGdpcmxvbixnaXJsb250b3AsZ2lybHNnb25ld2lsZCxn\
        b2F0Y3gsZ29hdHNlLGdvZGRhbW4sZ29ra3VuLGdvbGRlbnNob3dlcixnb29kcG9vcCxnb29naXJsLGdvb2ssZ29yZWdhc20sZ3Jh\
        dmUsZ3JvcGUsZ3JvdXBzZXgsZ3Nwb3QsZ3VybyxneXAsaGFuZGpvYixoYW5nLGhhcmRjb3JlLGhlbnRhaSxoZXJvaW4saGl0bGVy\
        LGhvbG9jYXVzdCxob21vZXJvdGljLGhvbmtleSxob29rZXIsaG9ybnksaG90Y2FybCxob3RjaGljayxob3d0b2tpbGwsaG93dG9t\
        dXJkZXIsaHVnZWZhdCxodW1waW5nLGlkaW90LGluY2VzdCxpbmp1bixpbnRlcmNvdXJzZSxqYWNrb2ZmLGphaWxiYWl0LGplbGx5\
        ZG9udXQsamVya29mZixqaWdhYm9vLGppZ2dhYm9vLGppZ2dlcmJvbyxqaWhhZCxqaXp6LGp1Z2dzLGtpa2Usa2lsbCxraW5iYWt1\
        LGtpbmtzdGVyLGtpbmt5LGtrayxrbm9iYmluZyxrcmF1dCxsZWF0aGVycmVzdHJhaW50LGxlYXRoZXJzdHJhaWdodGphY2tldCxs\
        ZW1vbnBhcnR5LGxpdmVzZXgsbG9saXRhLGxvc2VyLGxvdmVtYWtpbmcsbHluY2gsbWFrZW1lY29tZSxtYWxlc3F1aXJ0aW5nLG1h\
        c3R1cmJhdGUsbWFzdHVyYmF0aW5nLG1hc3R1cmJhdGlvbixtZW5hZ2VhdHJvaXMsbWV0aCxtaWxmLG1pc3Npb25hcnlwb3NpdGlv\
        bixtb2xlc3QsbW9uZyxtb3Jvbixtb3RoZXJmdWNrZXIsbW91bmRvZnZlbnVzLG1yaGFuZHMsbXVmZmRpdmVyLG11ZmZkaXZpbmcs\
        bXVyZGVyLG5ha2VkLG5hbWJsYSxuYXdhc2hpLG5hemksbmVncm8sbmVvbmF6aSxuaWdnYSxuaWdnZXIsbmlnbm9nLG5pbXBob21h\
        bmlhLG5pcHBsZSxuaXBwbGVzLG5zZncsbnNmd2ltYWdlcyxudWRlLG51ZGl0eSxudXR0ZW4sbnltcGhvLG55bXBob21hbmlhLG9j\
        dG9wdXNzeSxvbW9yYXNoaSxvbmVjdXB0d29naXJscyxvbmVndXlvbmVqYXIsb3JnYXNtLG9yZ3kscGFlZG8scGFlZG9waGlsZSxw\
        YWtpLHBhbnRpZXMscGFudHkscGVkbyxwZWRvYmVhcixwZWRvcGhpbGUscGVnZ2luZyxwZW5pcyxwaG9uZXNleCxwaWVjZW9mc2hp\
        dCxwaWtleSxwaXNzLHBpc3NpbmcscGlzc3BpZyxwbGF5Ym95LHBsZWFzdXJlY2hlc3QscG9sZXNtb2tlcixwb255cGxheSxwb29m\
        LHBvb24scG9vbnRhbmcscG9vcCxwb29wY2h1dGUscG9ybixwb3Jubyxwb3Jub2dyYXBoeSxwcmljayxwcmluY2VhbGJlcnRwaWVy\
        Y2luZyxwdGhjLHB1YmVzLHB1bmFueSxwdXNzeSxxdWVhZixxdWVlZixxdWltLHJhZ2hlYWQscmFnaW5nYm9uZXIscmFwZSxyYXBp\
        bmcscmFwaXN0LHJlY3R1bSxyZXRhcmQscmV2ZXJzZWNvd2dpcmwscmltam9iLHJpbW1pbmcscm9zeXBhbG0scm9zeXBhbG1hbmRo\
        ZXI1c2lzdGVycyxydXN0eXRyb21ib25lLHNhZGlzbSxzYW50b3J1bSxzY2F0LHNjaGxvbmcsc2Npc3NvcmluZyxzZW1lbixzZXgs\
        c2V4Y2FtLHNleG8sc2V4dWFsLHNleHVhbGl0eSxzZXh1YWxseSxzZXh5LHNoYXZlZGJlYXZlcixzaGF2ZWRwdXNzeSxzaGVtYWxl\
        LHNoaWJhcmksc2hpdCxzaGl0YmxpbXAsc2hpdHR5LHNob290LHNob3RhLHNocmltcGluZyxza2VldCxzbGFudGV5ZSxzbGF2ZSxz\
        bHV0LHNtdXQsc25hdGNoLHNub3diYWxsaW5nLHNvZG9taXplLHNvZG9teSxzcGFzdGljLHNwaWMsc3Bsb29nZSxzcGxvb2dlbW9v\
        c2Usc3Bvb2dlLHNwcmVhZGxlZ3Msc3B1bmssc3RhYixzdHJhcG9uLHN0cmFwcGFkbyxzdHJpcGNsdWIsc3R1cGlkLHN0eWxlZG9n\
        Z3ksc3VjayxzdWNrcyxzdWljaWRlLHN1aWNpZGVnaXJscyxzdWx0cnl3b21lbixzd2FzdGlrYSxzd2luZ2VyLHRhaW50ZWRsb3Zl\
        LHRhc3RlbXksdGVhYmFnZ2luZyx0ZXJyb3IsdGhyZWVzb21lLHRocm9hdGluZyx0aHVtYnppbGxhLHRpZWR1cCx0aWdodHdoaXRl\
        LHRpdCx0aXRzLHRpdHRpZXMsdGl0dHksdG9uZ3VlaW5hLHRvcGxlc3MsdG9zc2VyLHRvd2VsaGVhZCx0cmFubnksdHJpYmFkaXNt\
        LHR1YmdpcmwsdHVyZCx0dXNoeSx0d2F0LHR3aW5rLHR3aW5raWUsdHdvZ2lybHNvbmVjdXAsdWdseSx1bmRyZXNzaW5nLHVwc2tp\
        cnQsdXJldGhyYXBsYXksdXJvcGhpbGlhLHZhZ2luYSx2ZW51c21vdW5kLHZpYWdyYSx2aWJyYXRvcix2aW9sZXR3YW5kLHZvbWl0\
        LHZvcmFyZXBoaWxpYSx2b3lldXIsdm95ZXVyd2ViLHZveXVlcix2dWx2YSx3YW5rLHdlZWQsd2V0YmFjayx3ZXRkcmVhbSx3aGl0\
        ZXBvd2VyLHdob3JlLHdvcmxkc2V4LHdyYXBwaW5nbWVuLHdyaW5rbGVkc3RhcmZpc2gseHh4LHlhb2kseWVsbG93c2hvd2Vycyx5\
        aWZmeSx6b29waGlsaWEsYXJzZSxkYW1uLGhhdGU=
        """

    static let blocked: [String] = Data(base64Encoded: encodedBlocklist)
        .map { String(decoding: $0, as: UTF8.self).split(separator: ",").map(String.init) } ?? []

    private func hits(in joined: String, splitAt: Int?) -> [String] {
        let text = joined.lowercased()
        var found: [String] = []
        for word in Self.blocked {
            var from = text.startIndex
            while let range = text.range(of: word, range: from..<text.endIndex) {
                let start = text.distance(from: text.startIndex, to: range.lowerBound)
                let end = text.distance(from: text.startIndex, to: range.upperBound)
                if let split = splitAt { if start < split && split < end { found.append(word) } } else { found.append(word) }
                from = text.index(after: range.lowerBound)
            }
        }
        return found
    }

    func testNoSingleWordContainsAnythingOffensive() {
        for word in NameGenerator.adjectives + NameGenerator.nouns {
            XCTAssertTrue(hits(in: word, splitAt: nil).isEmpty, "\(word): \(hits(in: word, splitAt: nil))")
        }
    }

    func testNoPairMakesAnythingOffensiveAcrossTheJoin() {
        var checked = 0
        for adjective in NameGenerator.adjectives {
            for noun in NameGenerator.nouns {
                let found = hits(in: adjective + noun, splitAt: adjective.count)
                XCTAssertTrue(found.isEmpty, "\(adjective)\(noun): \(found)")
                checked += 1
            }
        }
        XCTAssertEqual(checked, NameGenerator.adjectives.count * NameGenerator.nouns.count)
        XCTAssertGreaterThanOrEqual(checked, 3_600)
    }

    func testTheWordListsAreTidyAndTheBlocklistIsReal() {
        for word in NameGenerator.adjectives + NameGenerator.nouns {
            XCTAssertTrue(word.allSatisfy { $0.isASCII && $0.isLetter }, word)
            XCTAssertEqual(word, word.prefix(1).uppercased() + word.dropFirst().lowercased(), "\(word) is capitalised")
        }
        XCTAssertEqual(Set(NameGenerator.adjectives).count, NameGenerator.adjectives.count, "No repeated adjective")
        XCTAssertEqual(Set(NameGenerator.nouns).count, NameGenerator.nouns.count, "No repeated noun")
        XCTAssertTrue(Set(NameGenerator.adjectives).isDisjoint(with: NameGenerator.nouns))
        XCTAssertGreaterThan(Self.blocked.count, 400, "The blocklist was not cut down")
        // The check really catches things.
        guard let listed = Self.blocked.first(where: { $0.count > 5 }) else { return XCTFail("The blocklist did not decode") }
        XCTAssertFalse(hits(in: listed, splitAt: nil).isEmpty, "A listed word is found")
        XCTAssertFalse(hits(in: listed, splitAt: 3).isEmpty, "Found across the join")
    }

    func testHandleCodesNeverSpellAnythingRude() {
        for _ in 0..<30_000 {
            let handle = Handle.generate(displayName: "PurpleCow")
            let code = String(handle.split(separator: ".").last ?? "").prefix(4)
            XCTAssertFalse(Handle.rudeFragments.contains { code.contains($0) }, handle)
            XCTAssertTrue(Handle.isValid(handle), handle)
        }
        XCTAssertTrue(Handle.rudeFragments.allSatisfy { fragment in fragment.allSatisfy { Handle.consonants.contains($0) } }, "Only fragments a code could contain")
    }

    func testEverySuggestedNameComesFromTheCheckedLists() {
        for _ in 0..<500 {
            let name = NameGenerator.suggest()
            let adjective = NameGenerator.adjectives.first { name.hasPrefix($0) && NameGenerator.nouns.contains(String(name.dropFirst($0.count))) }
            XCTAssertNotNil(adjective, name)
        }
    }
}
