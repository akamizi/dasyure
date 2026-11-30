package body Stabbypossum_Page is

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
      Status_Code  : Stabbypossum_HTTP_Response.Status_Number := 200)
      return Stabbypossum_HTTP_Response.Data is
     (Stabbypossum_HTTP_Response.Build
        (Content_Type, UString_Message => Item.Text,
         Status_Code => Status_Code));

end Stabbypossum_Page;
