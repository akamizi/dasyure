package body Dasyure_Page is

   procedure Add (Item : in out Page; Text : String) is
   begin
      Ada.Strings.Unbounded.Append (Item.Text, Text);
   end Add;

   procedure Add (Item : in out Page; Text : Ada.Strings.Unbounded.Unbounded_String) is
   begin
      Ada.Strings.Unbounded.Append (Item.Text, Text);
   end Add;

   function Length (Item : Page) return Natural is
     (Ada.Strings.Unbounded.Length (Item.Text));

   function Respond
     (Item         : Page;
      Content_Type : String;
      Status_Code  : Dasyure_HTTP_Response.Status_Number := 200)
      return Dasyure_HTTP_Response.Data is
     (Dasyure_HTTP_Response.Build
        (Content_Type, UString_Message => Item.Text,
         Status_Code => Status_Code));

end Dasyure_Page;
