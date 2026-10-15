package wang.ruiz.rwpass.fixture;

import android.app.Activity;
import android.os.Bundle;
import android.text.InputType;
import android.view.View;
import android.widget.*;

/** Separate receiving app. Contains only public disposable QA credentials. */
public final class LoginActivity extends Activity {
  @Override public void onCreate(Bundle state) {
    super.onCreate(state);
    LinearLayout layout = new LinearLayout(this);
    layout.setOrientation(LinearLayout.VERTICAL); layout.setPadding(40, 80, 40, 40);
    TextView heading = new TextView(this); heading.setText("RW Pass external Autofill fixture");
    layout.addView(heading);
    EditText user = new EditText(this); user.setId(1001); user.setHint("QA username");
    user.setInputType(InputType.TYPE_CLASS_TEXT); user.setAutofillHints(View.AUTOFILL_HINT_USERNAME);
    layout.addView(user);
    EditText pass = new EditText(this); pass.setId(1002); pass.setHint("QA password");
    pass.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
    pass.setAutofillHints(View.AUTOFILL_HINT_PASSWORD); layout.addView(pass);
    Button check = new Button(this); check.setText("Verify delivery"); layout.addView(check);
    TextView result = new TextView(this); layout.addView(result);
    check.setOnClickListener(v -> result.setText(
      user.getText().toString().equals("rw-qa-user") && pass.getText().toString().equals("rw-qa-password-2026")
        ? "PASS: exact username and password received"
        : (user.getText().length() == 0 && pass.getText().length() == 0 ? "EMPTY: no credentials received" : "FAIL: unexpected credentials")));
    setContentView(layout);
  }
}
