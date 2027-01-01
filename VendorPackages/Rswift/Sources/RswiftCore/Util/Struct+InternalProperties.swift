//
//  Struct+InternalProperties.swift
//  R.swift
//
//  Created by Mathijs Kadijk on 06-10-16.
//  Copyright © 2016 Mathijs Kadijk. All rights reserved.
//

import Foundation

extension Struct {
  func addingInternalProperties(forBundleIdentifier bundleIdentifier: String, hostingBundle: String? = nil) -> Struct {
    let hostingBundleValue: String
    if let bundleName = hostingBundle, !bundleName.isEmpty {
      hostingBundleValue = "Bundle(for: R.Class.self).path(forResource: \"\(bundleName)\", ofType: \"bundle\").flatMap(Bundle.init(path:)) ?? Bundle(for: R.Class.self)"
    } else {
      hostingBundleValue = "Bundle(for: R.Class.self)"
    }

    let internalProperties = [
      Let(
        comments: [],
        accessModifier: .filePrivate,
        isStatic: true,
        name: "hostingBundle",
        typeDefinition: .inferred(Type._Bundle),
        value: hostingBundleValue),
      Let(
        comments: [],
        accessModifier: .filePrivate,
        isStatic: true,
        name: "languageBundles",
        typeDefinition: .inferred(Type(module: "os", name: "OSAllocatedUnfairLock")),
        value: "OSAllocatedUnfairLock(initialState: [String: Bundle]())"),
      Let(
        comments: [],
        accessModifier: .filePrivate,
        isStatic: true,
        name: "missingTranslation",
        typeDefinition: .inferred(Type._String),
        value: "UUID().uuidString"),
      Let(
        comments: [],
        accessModifier: .filePrivate,
        isStatic: true,
        name: "applicationLocale",
        typeDefinition: .inferred(Type._Locale),
        value: "hostingBundle.preferredLocalizations.first.flatMap { Locale(identifier: $0) } ?? Locale.current")
    ]

    let internalClasses = [
      Class(accessModifier: .filePrivate, type: Type(module: .host, name: "Class"))
    ]

    let internalFunctions = [
      Function(
        availables: [],
        comments: ["Resolve an in-app language without advertising it as an Apple localization"],
        accessModifier: .internalLevel,
        isStatic: true,
        name: "languageBundle",
        generics: nil,
        parameters: [
          .init(name: "_", localName: "language", type: Type._String),
          .init(name: "in", localName: "resourceBundle", type: Type._Bundle, defaultValue: "hostingBundle")
        ],
        doesThrow: false,
        returnType: Type._Bundle.asOptional(),
        body: """
          // Only cache immutable app resources. Custom bundles resolve independently.
          let cache = resourceBundle === hostingBundle ? languageBundles : nil
          if let cached = cache?.withLock({ $0[language] }) { return cached }

          let url = resourceBundle.url(forResource: language, withExtension: nil, subdirectory: "AppLanguages")
            ?? resourceBundle.url(forResource: language, withExtension: "lproj")
          guard let bundle = url.flatMap(Bundle.init(url:)) else { return nil }
          cache?.withLock { bundles in
            if bundles.count < 64 { bundles[language] = bundle }
          }
          return bundle
          """,
        os: []
      ),
      Function(
        availables: [],
        comments: ["Load string from Info.plist file"],
        accessModifier: .filePrivate,
        isStatic: true,
        name: "infoPlistString",
        generics: nil,
        parameters: [
          .init(name: "path", type: Type._Array.withGenericArgs([Type._String])),
          .init(name: "key", type: Type._String)
        ],
        doesThrow: false,
        returnType: Type._String.asOptional(),
        body: """
          var dict = hostingBundle.infoDictionary
          for step in path {
            guard let obj = dict?[step] as? [String: Any] else { return nil }
            dict = obj
          }
          return dict?[key] as? String
          """,
        os: []
      ),
      Function(
        availables: [],
        comments: ["Find the first language with a nonempty value for this key"],
        accessModifier: .internalLevel,
        isStatic: true,
        name: "localeBundle",
        generics: nil,
        parameters: [
          .init(name: "tableName", type: Type._String),
          .init(name: "key", type: Type._String),
          .init(name: "preferredLanguages", type: Type._Array.withGenericArgs([Type._String])),
          .init(name: "in", localName: "resourceBundle", type: Type._Bundle, defaultValue: "hostingBundle")
        ],
        doesThrow: false,
        returnType: Type._Tuple.withGenericArgs([Type._Locale, Type._Bundle]).asOptional(),
        body: """
          func hasTranslation(in bundle: Bundle) -> Bool {
            // A missing table also returns the sentinel. Only empty values need
            // a file check, since a plural format may deliberately be empty.
            let value = bundle.localizedString(forKey: key, value: missingTranslation, table: tableName)
            guard value != missingTranslation else { return false }
            if !value.isEmpty { return true }
            guard let url = bundle.url(forResource: tableName, withExtension: "stringsdict") else { return false }
            return NSDictionary(contentsOf: url)?[key] != nil
          }

          // Try the first available locale immediately. Base comes second,
          // before the language code only when the exact locale exists.
          var fallbacks: [String] = []
          if let preferred = preferredLanguages.first {
            let locale = Locale(identifier: preferred)
            if let exact = languageBundle(locale.identifier, in: resourceBundle) {
              if hasTranslation(in: exact) { return (locale, exact) }
              fallbacks.append("Base")
              if let code = locale.languageCode, code != locale.identifier {
                fallbacks.append(code)
              }
            } else if let code = locale.languageCode, let language = languageBundle(code, in: resourceBundle) {
              if hasTranslation(in: language) { return (Locale(identifier: code), language) }
              fallbacks.append("Base")
            }
          }
          if let development = resourceBundle.developmentLocalization, !fallbacks.contains(development) {
            fallbacks.append(development)
          }
          for language in fallbacks {
            if let bundle = languageBundle(language, in: resourceBundle), hasTranslation(in: bundle) {
              return (Locale(identifier: language), bundle)
            }
          }

          // Check a table directly in the resource bundle last.
          let strings = resourceBundle.url(forResource: tableName, withExtension: "strings", subdirectory: nil, localization: nil)
          let stringsdict = resourceBundle.url(forResource: tableName, withExtension: "stringsdict", subdirectory: nil, localization: nil)
          if (strings != nil || stringsdict != nil) && hasTranslation(in: resourceBundle) {
            return (applicationLocale, resourceBundle)
          }
          return nil
          """,
        os: []
      )
    ]

    var externalStruct = self
    externalStruct.properties.append(contentsOf: internalProperties)
    externalStruct.functions.append(contentsOf: internalFunctions)
    externalStruct.classes.append(contentsOf: internalClasses)

    return externalStruct
  }
}
