//
//  oshitakuchuApp.swift
//  oshitakuchu
//
//  Created by chan-eri on 2026/03/03.
//

import SwiftUI

@main
struct oshitakuchuApp: App {
    @StateObject private var taskStore = TaskStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(taskStore)
        }
    }
}
