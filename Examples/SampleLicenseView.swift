import Foundation
import SwiftUI

/// Keeps the sample artwork's credit and full terms available without a network request.
struct SampleLicenseButton: View {
    @State private var showingLicenses = false

    var body: some View {
        Button(String(localized: "Licenses", table: "SampleLicenses"), systemImage: "doc.text") { showingLicenses = true }
            .sheet(isPresented: $showingLicenses) {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            NavigationLink(String(localized: "Software codecs", table: "SampleLicenses")) {
                                SoftwareCodecLicenseView()
                            }
                            #if canImport(PAGScreenObjects)
                            NavigationLink("PAG") {
                                ScrollView { Text(verbatim: pagNotices).textSelection(.enabled).padding() }
                            }
                            #endif
                            Text("8-bit Cat · Yaamin Mohamed").font(.headline)
                            #if !os(tvOS)
                            Link("LottieFiles", destination: URL(string: "https://lottiefiles.com/free-animation/8-bit-cat-BSlQH8qg6q")!)
                            #endif
                            #if os(tvOS)
                            ForEach(Array(licenseText.components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, paragraph in
                                Text(verbatim: paragraph).font(.body).focusable()
                            }
                            #else
                            Text(verbatim: licenseText).font(.body)
                                .textSelection(.enabled)
                            #endif
                        }
                        .frame(maxWidth: 800, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(24)
                    }
                    .navigationTitle(String(localized: "Licenses", table: "SampleLicenses"))
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(String(localized: "Done", table: "SampleLicenses")) { showingLicenses = false }
                        }
                    }
                }
            }
    }

    #if canImport(PAGScreenObjects)
    private var pagNotices: String {
        guard let url = Bundle.main.url(forResource: "PAGNotices.generated", withExtension: "txt") else { return "Missing PAG notices" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? "Missing PAG notices"
    }
    #endif

    private var licenseText: String {
        guard let url = Bundle.main.url(forResource: "LottieSampleLicense", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return String(localized: "License notices could not be loaded.", table: "SampleLicenses")
        }
        return text
    }
}

private struct SoftwareCodecLicenseView: View {
    private var text: String {
        guard let url = Bundle.main.url(forResource: "SoftwareCodecNotices", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return String(localized: "License notices could not be loaded.", table: "SampleLicenses")
        }
        return text
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                #if os(tvOS)
                ForEach(Array(text.components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, paragraph in
                    Text(verbatim: paragraph).focusable()
                }
                #else
                Text(verbatim: text).textSelection(.enabled)
                #endif
            }
            .frame(maxWidth: 800, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(24)
        }
        .navigationTitle(String(localized: "Software codecs", table: "SampleLicenses"))
    }
}
