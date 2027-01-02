#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  // LJ fork: keeps running without its window (lib/utils/linux_background.dart).
  GtkWindow* window;
  FlMethodChannel* window_channel;
  gboolean keep_running;
  gboolean start_hidden;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// LJ fork: the close button only hides the window, if Dart has said so.
static gboolean on_window_close(GtkWidget* window, GdkEvent* event, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (!self->keep_running) return FALSE;
  gtk_widget_hide(window);
  fl_method_channel_invoke_method(self->window_channel, "hidden", nullptr, nullptr, nullptr, nullptr);
  return TRUE;
}

static void on_window_destroyed(GtkWidget* window, gpointer user_data) {
  MY_APPLICATION(user_data)->window = nullptr;
}

static void quit(MyApplication* self) {
  if (self->window != nullptr) gtk_widget_destroy(GTK_WIDGET(self->window));
}

static void on_quit_action(GSimpleAction* action, GVariant* parameter, gpointer user_data) {
  quit(MY_APPLICATION(user_data));
}

static void on_window_call(FlMethodChannel* channel, FlMethodCall* call, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(call);
  if (g_strcmp0(method, "setKeepRunning") == 0) {
    self->keep_running = fl_value_get_bool(fl_method_call_get_args(call));
  } else if (g_strcmp0(method, "show") == 0) {
    if (self->window != nullptr) gtk_window_present(self->window);
  } else if (g_strcmp0(method, "quit") == 0) {
    fl_method_call_respond_success(call, nullptr, nullptr);
    quit(self);
    return;
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  fl_method_call_respond_success(call, nullptr, nullptr);
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  // LJ fork: started again while running: bring back the window.
  if (self->window != nullptr) {
    gtk_window_present(self->window);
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
  // Lines added to the template start
  // Please re-add these lines after updating the linux build files
  // If the user explicitly requests to disable the header bar, switch back to 
  // using a traditional title bar
  const gchar* gtk_csd_env = g_getenv("GTK_CSD");
  if (gtk_csd_env != nullptr && g_strcmp0(gtk_csd_env, "1") != 0)
    use_header_bar = FALSE;
  // Lines added to the template end
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
      // Lines added to the template start
      // Please re-add these lines after updating the linux build files
      // Disable libhandy here, otherwise the close button disappears on KDE X11
      g_setenv("GTK_CSD", "0", TRUE);
      // Lines added to the template end
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "LegacyChat");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "LegacyChat");
  }

  gtk_window_set_default_size(window, 864, 720);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  // LJ fork: see on_window_close.
  self->window = window;
  g_signal_connect(window, "delete-event", G_CALLBACK(on_window_close), self);
  g_signal_connect(window, "destroy", G_CALLBACK(on_window_destroyed), self);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "io.github.ljlongwing.legacychat/window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->window_channel, on_window_call, self, nullptr);

  gtk_widget_show(GTK_WIDGET(view));
  if (self->start_hidden) {
    // Runs the app without showing it.
    gtk_widget_realize(GTK_WIDGET(view));
  } else {
    gtk_widget_show(GTK_WIDGET(window));
  }
  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application, gchar*** arguments, int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);
  self->start_hidden = g_strv_contains(*arguments, "--hidden");

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
     g_warning("Failed to register: %s", error->message);
     *exit_status = 1;
     return TRUE;
  }

  // Already running, and this is only the start at sign-in: nothing to show.
  if (!(self->start_hidden && g_application_get_is_remote(application))) {
    g_application_activate(application);
  }
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  //MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);

  // LJ fork: closing may only hide the window, so there is a key to quit.
  g_autoptr(GSimpleAction) quit_action = g_simple_action_new("quit", nullptr);
  g_signal_connect(quit_action, "activate", G_CALLBACK(on_quit_action), application);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(quit_action));
  const gchar* quit_keys[] = {"<Primary>q", nullptr};
  gtk_application_set_accels_for_action(GTK_APPLICATION(application), "app.quit", quit_keys);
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
  g_clear_object(&self->window_channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line = my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID,
                                     nullptr));
}
