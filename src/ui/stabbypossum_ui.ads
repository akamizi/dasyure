with Stabbypossum_HTTP_Response;
with Stabbypossum_HTTP_Request;

with Stabbypossum_Server_Config;
with Stabbypossum_UI_Panels;
with Stabbypossum_Storage;

package Stabbypossum_UI is
   function Greeting_Page
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   --  In_Settings puts the page inside the administrative shell: the
   --  same view, with the black sidebar beside it.  People is rendered
   --  by the same code whether it is a destination of its own or a
   --  panel, which is why moving it cost nothing.
   function Admin_Page
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config;
      View   : String := "home";
      Resource : String := "";
      In_Settings : Boolean := False) return Stabbypossum_HTTP_Response.Data;

   function Public_Page
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config;
      Viewer_UID : String := "") return Stabbypossum_HTTP_Response.Data;

   --  One post with its conversation, for anybody.  The address a post
   --  declares as its own must open in a browser.
   function Public_Status_Page
     (User       : Stabbypossum_Storage.User;
      Config     : Stabbypossum_Server_Config.Server_Config;
      Post_ID    : String;
      Viewer_UID : String := "") return Stabbypossum_HTTP_Response.Data;

   function Authorize_Interaction_Page
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   function Auth_Interaction_Bridge
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   --  Where a visitor sent here by another site ends: FEP-3b86's
   --  on-success and on-cancel.  "(close)" closes the window; an https
   --  address is shown, with a link to it, and never redirected to.
   function Leave_Page
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   --  FEP-3b86 Create: a page elsewhere sends a visitor here with text to
   --  post.  The page asks who they are, then opens their Home with the
   --  text in the compose box.
   function Share_Page
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   function Settings_Page
     (User     : Stabbypossum_Storage.User;
      Config   : Stabbypossum_Server_Config.Server_Config;
      Which : Stabbypossum_UI_Panels.Form_Panel :=
        Stabbypossum_UI_Panels.Profile) return Stabbypossum_HTTP_Response.Data;

   --  The accounts on this instance.  Adding one and removing one are
   --  the two things this page does, and removing is not reversible.
   function Users_Page
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config;
      Notice : String := "") return Stabbypossum_HTTP_Response.Data;

   function Save_Users
     (Request : Stabbypossum_HTTP_Request.Data;
      User    : Stabbypossum_Storage.User;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   --  How the instance is doing: lights, the last two days hour by
   --  hour, and the tables behind them.  The administrator's only.
   function Stats_Page
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   --  The mail account this instance sends through.  The password is
   --  never rendered back, so an empty field means "leave it alone".
   function SMTP_Page
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config;
      Notice : String := "") return Stabbypossum_HTTP_Response.Data;

   function Save_SMTP
     (Request : Stabbypossum_HTTP_Request.Data;
      User    : Stabbypossum_Storage.User;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   --  A table of rules on remote senders: the reader's own on remote
   --  accounts, or, with Instance, the administrator's on remote
   --  instances.  Prefill is what the add form starts with, the account
   --  or the host a profile's Flag or Limit came from.
   function Policy_Page
     (User     : Stabbypossum_Storage.User;
      Config   : Stabbypossum_Server_Config.Server_Config;
      Instance : Boolean;
      Prefill  : String := "";
      Notice   : String := "") return Stabbypossum_HTTP_Response.Data;

   --  Adds, changes or removes one row, by hand, and answers with the
   --  page.
   function Save_Policy
     (Request  : Stabbypossum_HTTP_Request.Data;
      User     : Stabbypossum_Storage.User;
      Config   : Stabbypossum_Server_Config.Server_Config;
      Instance : Boolean) return Stabbypossum_HTTP_Response.Data;

   --  The flags the administrator added to the built-in reasons, with
   --  their numbers; the built-in ones are not listed.
   function Flags_Page
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config;
      Notice : String := "") return Stabbypossum_HTTP_Response.Data;

   --  Adds, changes or removes one flag, and answers with the page.  A
   --  flag that a row carries is not removed.
   function Save_Flags
     (Request : Stabbypossum_HTTP_Request.Data;
      User    : Stabbypossum_Storage.User;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   --  The account lists: each one taken away as a Mastodon CSV, and
   --  every one but the followers brought back.
   function Account_Lists_Page
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   --  The remote communities this account follows: whether each one lets
   --  it post, and a button to leave it.
   function Groups_Page
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config;
      Notice : String := "")
      return Stabbypossum_HTTP_Response.Data;

   --  Follows the group the form's "group" names -- !name@host, @name@host
   --  or its address -- once it is found and is a Group.
   function Follow_Group
     (Request : Stabbypossum_HTTP_Request.Data;
      User    : Stabbypossum_Storage.User;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   --  Leaves the group named by the form's "actor", if it is one this
   --  account follows, and goes back to the page.
   function Unfollow_Group
     (Request : Stabbypossum_HTTP_Request.Data;
      User    : Stabbypossum_Storage.User;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   --  One list as a file to save; File is "<list>.csv".
   function Export_Account_List
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config;
      File   : String) return Stabbypossum_HTTP_Response.Data;

   --  An uploaded list, queued; List is "following", "muted" or
   --  "blocked".  Answers with the page, where the batch is counted.
   function Import_Account_List
     (Request : Stabbypossum_HTTP_Request.Data;
      User    : Stabbypossum_Storage.User;
      Config  : Stabbypossum_Server_Config.Server_Config;
      List    : String) return Stabbypossum_HTTP_Response.Data;

   function Instance_Profile_Page
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   function Save_Settings
     (Request : Stabbypossum_HTTP_Request.Data;
      User    : Stabbypossum_Storage.User;
      Config  : Stabbypossum_Server_Config.Server_Config;
      API_Mode : Boolean := False;
      Which    : Stabbypossum_UI_Panels.Form_Panel :=
        Stabbypossum_UI_Panels.Profile) return Stabbypossum_HTTP_Response.Data;

   function Save_Instance_Profile
     (Request : Stabbypossum_HTTP_Request.Data;
      User    : Stabbypossum_Storage.User;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   function Export_Resettling_Key
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config) return Stabbypossum_HTTP_Response.Data;

   function Import_Resettling_Key
     (Request : Stabbypossum_HTTP_Request.Data;
      User    : Stabbypossum_Storage.User;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   --  The account this one is also known as (alsoKnownAs), as an address
   --  or a URL; empty clears it.  Published with an Update.
   function Set_Linked_Account
     (Request : Stabbypossum_HTTP_Request.Data;
      User    : Stabbypossum_Storage.User;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   --  FEP-7628: this account moves to another one, which has to list it
   --  in alsoKnownAs.  Read-only from then, deleted after the days the
   --  queue keeps a moved account.
   function Move_Account
     (Request : Stabbypossum_HTTP_Request.Data;
      User    : Stabbypossum_Storage.User;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   function Static_Asset (Request : Stabbypossum_HTTP_Request.Data) return Stabbypossum_HTTP_Response.Data;
end Stabbypossum_UI;
