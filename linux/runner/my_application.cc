#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  FlMethodChannel* navigation_channel;
  FlBasicMessageChannel* accessibility_channel;
  GtkWidget* view;
  gboolean navigation_ready;
  gchar* pending_url;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void forward_url(MyApplication* self, const gchar* address) {
  if (!self->navigation_ready) {
    g_free(self->pending_url);
    self->pending_url = g_strdup(address);
    return;
  }
  g_autoptr(FlValue) url = fl_value_new_string(address);
  fl_method_channel_invoke_method(self->navigation_channel, "openUrl", url,
                                 nullptr, nullptr, nullptr);
}

static void navigation_method_call(FlMethodChannel*, FlMethodCall* call,
                                   gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (g_strcmp0(fl_method_call_get_name(call), "ready") != 0) {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  self->navigation_ready = TRUE;
  if (self->pending_url != nullptr) {
    forward_url(self, self->pending_url);
    g_clear_pointer(&self->pending_url, g_free);
  }
  fl_method_call_respond_success(call, nullptr, nullptr);
}

// What the app wants a screen reader to say. Flutter 3.32 on Linux drops
// these messages: its engine has no handler for the channel (one came with
// flutter/flutter#179484, in a later Flutter, which does what is done here).
// With a newer Flutter this handler takes the engine's place and can go.
static void accessibility_message(FlBasicMessageChannel* channel,
                                  FlValue* message,
                                  FlBasicMessageChannelResponseHandle* handle,
                                  gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  fl_basic_message_channel_respond(channel, handle, nullptr, nullptr);
  if (self->view == nullptr || message == nullptr ||
      fl_value_get_type(message) != FL_VALUE_TYPE_MAP) {
    return;
  }
  FlValue* type = fl_value_lookup_string(message, "type");
  FlValue* data = fl_value_lookup_string(message, "data");
  if (type == nullptr || fl_value_get_type(type) != FL_VALUE_TYPE_STRING ||
      g_strcmp0(fl_value_get_string(type), "announce") != 0 ||
      data == nullptr || fl_value_get_type(data) != FL_VALUE_TYPE_MAP) {
    return;
  }
  FlValue* text = fl_value_lookup_string(data, "message");
  if (text == nullptr || fl_value_get_type(text) != FL_VALUE_TYPE_STRING) {
    return;
  }
  FlValue* assertiveness = fl_value_lookup_string(data, "assertiveness");
  const gboolean assertive =
      assertiveness != nullptr &&
      fl_value_get_type(assertiveness) == FL_VALUE_TYPE_INT &&
      fl_value_get_int(assertiveness) == 1;
  AtkObject* accessible = gtk_widget_get_accessible(self->view);
  if (accessible == nullptr) {
    return;
  }
  // "notification" since ATK 2.50 (1 polite, 2 assertive), "announcement"
  // since 2.46. An older desktop has neither, and nothing is said.
  if (g_signal_lookup("notification", ATK_TYPE_OBJECT) != 0) {
    g_signal_emit_by_name(accessible, "notification",
                          fl_value_get_string(text), assertive ? 2 : 1);
  } else if (g_signal_lookup("announcement", ATK_TYPE_OBJECT) != 0) {
    g_signal_emit_by_name(accessible, "announcement",
                          fl_value_get_string(text));
  }
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* existing = gtk_application_get_active_window(GTK_APPLICATION(application));
  if (existing != nullptr) {
    gtk_window_present(existing);
    return;
  }
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "AI-2 Gopher");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "AI-2 Gopher");
  }

  gtk_window_set_default_size(window, 1280, 720);
  gtk_widget_show(GTK_WIDGET(window));

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->navigation_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "org.gopherclient/navigation", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->navigation_channel,
                                           navigation_method_call, self, nullptr);

  self->view = GTK_WIDGET(view);
  g_object_add_weak_pointer(G_OBJECT(view),
                            reinterpret_cast<gpointer*>(&self->view));
  g_autoptr(FlStandardMessageCodec) message_codec =
      fl_standard_message_codec_new();
  self->accessibility_channel = fl_basic_message_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "flutter/accessibility", FL_MESSAGE_CODEC(message_codec));
  fl_basic_message_channel_set_message_handler(
      self->accessibility_channel, accessibility_message, self, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Forward new URLs into the existing window through the session D-Bus instance.
static int my_application_command_line(GApplication* application, GApplicationCommandLine* command_line) {
  MyApplication* self = MY_APPLICATION(application);
  g_auto(GStrv) arguments = g_application_command_line_get_arguments(command_line, nullptr);
  const gboolean running = self->navigation_channel != nullptr;
  if (!running) {
    g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
    self->dart_entrypoint_arguments = g_strdupv(arguments + 1);
  }
  g_application_activate(application);
  if (running && arguments[1] != nullptr) {
    forward_url(self, arguments[1]);
  }
  return 0;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  //MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  //MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->navigation_channel);
  g_clear_object(&self->accessibility_channel);
  g_clear_pointer(&self->pending_url, g_free);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->command_line = my_application_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID,
                                     "flags", G_APPLICATION_HANDLES_COMMAND_LINE,
                                     nullptr));
}
