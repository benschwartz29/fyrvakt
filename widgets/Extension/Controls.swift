import AppIntents
import SwiftUI
import WidgetKit

// Control Center, the Lock Screen's bottom corners and the Action Button (iOS 18).

@available(iOS 18.0, *)
struct GetMeHomeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "control.ride") {
            ControlWidgetButton(action: OpenInstinctRouteIntent(route: .ride)) {
                Label("Get me home", systemImage: "house.fill")
            }
        }
        .displayName("Get me home")
        .description("Opens Fyrvakt to ask for a ride home. It confirms first.")
    }
}

@available(iOS 18.0, *)
struct NewTodoControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "control.todo") {
            ControlWidgetButton(action: OpenInstinctRouteIntent(route: .todo)) {
                Label("New to-do", systemImage: "plus.circle")
            }
        }
        .displayName("New to-do")
        .description("Jot down a to-do in Fyrvakt.")
    }
}

@available(iOS 18.0, *)
struct NoteControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "control.note") {
            ControlWidgetButton(action: OpenInstinctRouteIntent(route: .note)) {
                Label("Note to your agent", systemImage: "note.text")
            }
        }
        .displayName("Note to your agent")
        .description("Tell your agent something to act on.")
    }
}
