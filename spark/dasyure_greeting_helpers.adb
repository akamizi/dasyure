with Dasyure_Legacy_Names;
with Dasyure_String_Helpers;

package body Dasyure_Greeting_Helpers
  with SPARK_Mode
is
   function Description_Within_Limit (Value : String) return Boolean is
   begin
      return Value'Length <= Max_Description_Length;
   end Description_Within_Limit;

   function Show_Admin_Profile
     (Viewer_UID, Admin_Account : String) return Boolean
   is
   begin
      return Viewer_UID'Length = 0 and then Admin_Account'Length > 0;
   end Show_Admin_Profile;

   function Show_Dashboard (Viewer_UID : String) return Boolean is
   begin
      return Viewer_UID'Length > 0;
   end Show_Dashboard;

   function Use_Bundled_Template (Template : String) return Boolean is
      function Is_Marker (Marker : String) return Boolean is
        (Template = Marker
         or else Template = Marker & ASCII.LF
         or else Template = Marker & ASCII.CR & ASCII.LF)
      with Pre => Marker'First = 1 and then Marker'Length <= 64;

      function Contains (Text : String) return Boolean is
        (Dasyure_String_Helpers.Contains_ASCII_Case_Insensitive
           (Template, Text));

      --  The layouts older releases generated, under either name.
      function Generated_By (Product : String) return Boolean is
        ((Contains ("This is a Fediverse instance running " & Product)
          and then Contains ("There is no automatic sign-up process")
          and then Contains ("Powered by " & Product))
         or else
           (Contains ("is a Fediverse instance that uses the ActivityPub")
            and then Contains ("there is no automatic sign-up process")
            and then Contains ("powered by " & Product)))
      with Pre => Product'Length <= 32;
   begin
      return Is_Marker (Default_Template_Marker)
        or else Is_Marker
          ("%" & Dasyure_Legacy_Names.Legacy_Word & "_default_greeting%")
        or else Generated_By ("Dasyure")
        or else Generated_By (Dasyure_Legacy_Names.Legacy_Product)
        or else Generated_By (Dasyure_Legacy_Names.Previous_Product);
   end Use_Bundled_Template;
end Dasyure_Greeting_Helpers;
